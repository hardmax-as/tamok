import Foundation
import TamokProtocol

/// The first load is history. Read appended messages and the new suffix of assistant rows already on screen.
///
/// Auto-read speaks only replies that arrive after it was armed (`armedAt`: Read Aloud turned on, or the app came
/// to the foreground). A reply stamped earlier, a reload that brings history back after an empty transcript, and an
/// earlier reply that reappears under a new ID are history, never read again.
struct SpokenReplies {
  /// Host and phone clocks agree to within this.
  static let clockSlack: TimeInterval = 5
  private var previous: [TranscriptEntry]?
  private var armedAt: Date
  /// Monotone session memory so multi-frame `replace=true` transcript splits, shifted entry IDs, or
  /// background/foreground reloads never cause an already-spoken reply to be queued and looped again.
  private var spokenByID: [String: String] = [:]
  private var heardTexts: Set<String> = []

  init(armedAt: Date = Date()) {
    self.armedAt = armedAt
  }

  /// Assistant prose Read Aloud may speak: not a tool call, tool output or special row.
  static func isSpeakable(_ entry: TranscriptEntry) -> Bool {
    entry.role == .assistant && entry.kind == nil && entry.toolName == nil && entry.toolResult == nil
      && !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Marks all currently loaded replies as history while preserving everything already heard earlier in the session.
  mutating func rearm(entries: [TranscriptEntry]?, armedAt: Date = Date()) {
    self.armedAt = armedAt
    previous = entries
    recordHistory(entries)
  }

  /// Marks a manually played reply as heard so auto-read never immediately queues it again.
  mutating func markHeard(entryId: String?, text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    heardTexts.insert(text)
    if let entryId {
      if let existing = spokenByID[entryId], existing.count >= text.count {
        return
      }
      spokenByID[entryId] = text
    }
  }

  mutating func update(_ entries: [TranscriptEntry]?, language: VoiceLanguage) -> [String] {
    defer { previous = entries }
    guard let entries else { return [] }
    guard let previous else {
      recordHistory(entries)
      return []
    }
    guard previous != entries else { return [] }
    let known = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    let lastShared = entries.lastIndex { known[$0.id] != nil }
    guard previous.isEmpty || lastShared != nil else {
      recordHistory(entries)
      return []
    }

    var words: [String] = []
    for (index, entry) in entries.enumerated() where Self.isSpeakable(entry) {
      let addition: String
      if let prior = spokenByID[entry.id] ?? known[entry.id]?.text {
        spokenByID[entry.id] = entry.text.count >= prior.count ? entry.text : prior
        heardTexts.insert(entry.text)
        guard entry.text.hasPrefix(prior), entry.text != prior else { continue }
        let current = Self.spokenText(for: entry.text, language: language)
        let before = Self.spokenText(for: prior, language: language)
        guard current.hasPrefix(before) else { continue }
        addition = String(current.dropFirst(before.count))
      } else {
        let alreadyHeard = heardTexts.contains(entry.text)
        spokenByID[entry.id] = entry.text
        heardTexts.insert(entry.text)
        guard index > (lastShared ?? -1), !alreadyHeard, arrivedAfterArming(entry) else { continue }
        addition = Self.spokenText(for: entry.text, language: language)
      }
      let trimmed = addition.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        words.append(trimmed)
      }
    }
    return words
  }

  private mutating func recordHistory(_ entries: [TranscriptEntry]?) {
    guard let entries else { return }
    for entry in entries where Self.isSpeakable(entry) {
      if let existing = spokenByID[entry.id], existing.count >= entry.text.count {
        heardTexts.insert(entry.text)
        continue
      }
      spokenByID[entry.id] = entry.text
      heardTexts.insert(entry.text)
    }
  }

  private func arrivedAfterArming(_ entry: TranscriptEntry) -> Bool {
    guard let timestamp = entry.timestamp else { return true }
    return timestamp >= armedAt.addingTimeInterval(-Self.clockSlack)
  }

  /// Lightweight language hint for single-message Read Aloud so Norwegian messages read with a Norwegian voice
  /// and English messages read with an English voice even when the user switches languages mid-session.
  static func preferredLanguage(for text: String, fallback: VoiceLanguage) -> VoiceLanguage {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return fallback }
    if trimmed.contains(where: { "æøåÆØÅ".contains($0) }) {
      return .norwegian
    }
    let words = trimmed.lowercased()
      .split { !$0.isLetter }
      .prefix(60)
      .map(String.init)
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

  /// Cleans Markdown, skips fenced code blocks, shortens long URLs to domains, and shortens deep file paths to
  /// basenames so spoken replies stay crisp and natural.
  static func spokenText(for text: String, language: VoiceLanguage) -> String {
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
      if block?.components.contains(where: {
        if case .codeBlock = $0.kind {
          true
        } else {
          false
        }
      }) == true {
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
    var out = raw
    // Shorten long URLs to their host so TTS does not spell out query strings and hashes.
    out = out.replacing(/https?:\/\/[^\s)>\]]+/) { match in
      guard let url = URL(string: String(match.0)), let host = url.host() else { return "link" }
      return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    // Shorten deep Unix paths (/Users/.../Foo.swift) to their filename.
    out = out.replacing(/(?:\/[A-Za-z0-9._~+-]+){3,}/) { match in
      let path = String(match.0)
      let name = URL(fileURLWithPath: path).lastPathComponent
      return name.isEmpty ? path : name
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
