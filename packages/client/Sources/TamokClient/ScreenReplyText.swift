import Foundation
import TamokProtocol

/// The screen fallback for streaming reply text (TAM-44): the agent's last text block on its terminal screen,
/// with the terminal's hard wraps joined back. Used only when the host sends no hook text (docs/STACK.md,
/// "Streaming reply text": Claude's `MessageDisplay` hook first; Codex has no read-only stream).
///
/// Screen scraping (docs/CLAUDE.md, non-negotiable 4), checked against Claude Code 2.1.332 and Codex 0.169.0
/// screens on 2026-11-28 (Tests/TamokClientTests/Fixtures/screens):
/// - the prompt area starts at the topmost rule among the bottom rows (Claude) or at the last `›` row (Codex);
/// - a block starts at a row with text in column 0 and runs on through blank and indented rows;
/// - Claude's text blocks start with `⏺ `, Codex's with `• `; a block with a tool row (`⎿`, `└`, `│`) or a
///   tool header (`⏺ Bash(`, `• Ran …`) is a tool call, and agent notices (`⏺ Compacted while idle …`) are not
///   replies either: those give nothing rather than stale text;
/// - status blocks (spinner lines, `✻ Baked for 10s`, `• Working (…)`, `※ recap`) are skipped;
/// - a row is a wrap of the one above when the next word would not have fitted on that row; list items and
///   paragraphs keep their own lines.
///
/// The screen is untrusted: the result is plain text for `Text(verbatim:)`, at most `maxCharacters` long.
public nonisolated struct ScreenReplyText: Equatable, Sendable {
  public static let maxCharacters = StreamingText.maxCharacters
  /// Bottom rows searched for the start of the prompt area.
  static let promptWindow = 24
  static let maxRows = 400

  public let text: String
  /// The block started above the top of the screen, or the text was cut to `maxCharacters`.
  public let truncated: Bool

  public init(text: String, truncated: Bool) {
    self.text = text
    self.truncated = truncated
  }

  private enum Agent {
    case claude
    case codex

    var bullet: String {
      self == .claude ? "⏺" : "•"
    }

    var prompt: String {
      self == .claude ? "❯" : "›"
    }
  }

  /// Nil when the screen holds no reply text (a tool runs, a dialog is open, nothing written yet), or for an
  /// agent whose layout is not known.
  public init?(vt: String, agent: String) {
    let name = agent.lowercased()
    let kind: Agent
    if name.contains("claude") {
      kind = .claude
    } else if name.contains("codex") {
      kind = .codex
    } else {
      return nil
    }
    let rows = VTSanitizer.plainText(vt)
      .split(separator: "\n", omittingEmptySubsequences: false)
      .suffix(Self.maxRows)
      .map { Self.trimTrailing(String($0)) }
    let cut = Self.promptCut(rows, agent: kind)
    let width = max(rows.map(\.count).max() ?? 0, 20)
    guard let block = Self.lastReplyBlock(Array(rows[..<cut]), agent: kind) else { return nil }
    var text = Self.join(block.rows, width: width)
    var truncated = block.headless
    if text.count > Self.maxCharacters {
      text = String(text.suffix(Self.maxCharacters))
      truncated = true
    }
    guard !text.isEmpty else { return nil }
    self.text = text
    self.truncated = truncated
  }

  // MARK: Layout

  private static func promptCut(_ rows: [String], agent: Agent) -> Int {
    var cut = rows.count
    for index in rows.indices.reversed().prefix(promptWindow) {
      switch agent {
      case .claude:
        if isRule(rows[index]) {
          cut = index
        }
      case .codex:
        if rows[index].hasPrefix("› ") || rows[index] == "›" {
          return index
        }
      }
    }
    return cut
  }

  static func isRule(_ row: String) -> Bool {
    row.firstMatch(of: /^\s*[─━]{20,}/) != nil || row.firstMatch(of: /^\s*[╭╰][─━]{6,}/) != nil
  }

  private struct Block {
    var rows: [String]
    /// The block's first row is not on the screen.
    var headless: Bool
  }

  /// Splits the rows above the prompt into blocks and returns the reply text of the last one that matters.
  private static func lastReplyBlock(_ rows: [String], agent: Agent) -> Block? {
    var blocks: [Block] = []
    for row in rows {
      if let first = row.first, !first.isWhitespace {
        blocks.append(Block(rows: [row], headless: false))
      } else if blocks.isEmpty {
        if !row.allSatisfy(\.isWhitespace) {
          blocks.append(Block(rows: [row], headless: true))
        }
      } else {
        blocks[blocks.count - 1].rows.append(row)
      }
    }
    for block in blocks.reversed() {
      let head = block.rows[0]
      if !block.headless, isStatus(head, agent: agent) {
        continue
      }
      if block.headless {
        return isTool(block, agent: agent) ? nil : Block(rows: textRows(block, agent: agent), headless: true)
      }
      guard head.hasPrefix(agent.bullet + " ") || head == agent.bullet else { return nil }
      if isTool(block, agent: agent) || isNotice(head, agent: agent) {
        return nil
      }
      return Block(rows: textRows(block, agent: agent), headless: false)
    }
    return nil
  }

  /// Spinner and turn lines between the reply and the prompt.
  private static func isStatus(_ head: String, agent: Agent) -> Bool {
    if head.hasPrefix("※ ") || LiveScreenTail.activityText(head) != nil || LiveScreenTail.isTip(head) {
      return true
    }
    switch agent {
    case .claude:
      // "✻ Baked for 10s · done 3:12 PM", "✻ Waiting for 2 background agents", "· Unfurling… (4s)".
      return head.firstMatch(of: /^[·✢✳✶✻✽✺✹*]\s+\S/) != nil
    case .codex:
      return head.hasPrefix("• Working (") || head.hasPrefix("• Queued ") || head.hasPrefix("■ ")
        || head.hasPrefix("⚠ ")
    }
  }

  private static let codexToolVerbs: Set = [
    "Ran", "Running", "Explored", "Exploring", "Edited", "Editing", "Called", "Calling", "Viewed", "Searched",
    "Searching", "Browsing", "Interacted", "Waited", "Waiting", "Exited", "Deleted", "Failed",
  ]

  private static func isTool(_ block: Block, agent: Agent) -> Bool {
    let body = block.headless ? block.rows : Array(block.rows.dropFirst())
    let toolRow = body.contains { row in
      let trimmed = row.drop { $0.isWhitespace }
      return trimmed.hasPrefix("⎿") || trimmed.hasPrefix("└") || trimmed.hasPrefix("│")
        || row.firstMatch(of: /^\s+\d+\s[+-]/) != nil
    }
    guard !toolRow else { return true }
    guard !block.headless else { return false }
    let head = block.rows[0]
    switch agent {
    case .claude:
      return head.firstMatch(of: /^⏺ [A-Z][A-Za-z ]{0,40}\(/) != nil
    case .codex:
      let word = head.dropFirst(2).prefix { !$0.isWhitespace }
      return codexToolVerbs.contains(String(word)) || head.hasPrefix("• Context compacted")
    }
  }

  /// Claude's one-line notices that use the reply bullet.
  private static func isNotice(_ head: String, agent: Agent) -> Bool {
    guard agent == .claude else { return false }
    return head.hasPrefix("⏺ Compacted while idle") || head.hasPrefix("⏺ Agent \"")
      || head.firstMatch(of: /^⏺ \d+ background agents? launched/) != nil
  }

  /// The block's rows without the bullet and the two-column indent, trailing blank rows and Codex's
  /// "Worked for 11s • 15:17" footer removed.
  private static func textRows(_ block: Block, agent: Agent) -> [String] {
    var rows: [String] = block.rows.enumerated().map { index, row in
      if index == 0, !block.headless {
        return String(row.dropFirst(agent.bullet.count).drop { $0 == " " })
      }
      return row.hasPrefix("  ") ? String(row.dropFirst(2)) : row.trimmingCharacters(in: .whitespaces)
    }
    while let last = rows.last, last.allSatisfy(\.isWhitespace) || isFooter(last, agent: agent) {
      rows.removeLast()
    }
    return rows
  }

  private static func isFooter(_ row: String, agent: Agent) -> Bool {
    agent == .codex && row.firstMatch(of: /^\s*(─\s*)?Worked for \S+/) != nil
  }

  // MARK: Joining

  /// Joins wrapped rows with a space; blank rows separate paragraphs; list items and indented rows that would
  /// have fitted on the row above start a new line.
  static func join(_ rows: [String], width: Int) -> String {
    var lines: [String] = []
    var previousLength = 0
    for row in rows {
      if row.allSatisfy(\.isWhitespace) {
        lines.append("")
        previousLength = 0
        continue
      }
      let content = row.trimmingCharacters(in: .whitespaces)
      let firstWord = content.prefix { !$0.isWhitespace }.count
      // The row on screen was `2 + previousLength` columns wide (the indent was stripped).
      let wrapped = !lines.isEmpty && !(lines.last ?? "").isEmpty && !isListItem(content)
        && previousLength + 2 + 1 + firstWord > width
      if wrapped {
        lines[lines.count - 1] += " " + content
      } else {
        lines.append(content)
      }
      previousLength = row.count
    }
    while lines.first?.isEmpty == true {
      lines.removeFirst()
    }
    return lines.joined(separator: "\n")
  }

  private static func isListItem(_ content: String) -> Bool {
    content.firstMatch(of: /^([-*•]|\d{1,3}[.)])\s/) != nil
  }

  private static func trimTrailing(_ row: String) -> String {
    var row = row
    while let last = row.last, last.isWhitespace {
      row.removeLast()
    }
    return row
  }
}

/// What the live card shows as the streaming reply (TAM-44): the host's text when it has some (Claude's
/// `MessageDisplay` hook), else the screen fallback; nothing once the transcript holds the message.
public nonisolated struct LiveReply: Equatable, Sendable {
  public let text: String
  public let truncated: Bool
  public let source: StreamingText.Source

  public init(text: String, truncated: Bool, source: StreamingText.Source) {
    self.text = text
    self.truncated = truncated
    self.source = source
  }

  public static func pick(streaming: StreamingText?, screen: ScreenReplyText?, transcript: [TranscriptEntry])
    -> LiveReply?
  {
    let candidate: LiveReply? = if let streaming, !streaming.text.isEmpty {
      LiveReply(text: streaming.text, truncated: streaming.truncated, source: streaming.source)
    } else if let screen {
      LiveReply(text: screen.text, truncated: screen.truncated, source: .screen)
    } else {
      nil
    }
    guard let candidate else { return nil }
    return isInTranscript(candidate.text, transcript) ? nil : candidate
  }

  /// True when the current turn's last assistant message already ends with this text (whitespace ignored):
  /// the final message replaces the streamed one.
  static func isInTranscript(_ text: String, _ transcript: [TranscriptEntry]) -> Bool {
    guard let last = transcript.last(where: { $0.role == .assistant || $0.role == .user }),
          last.role == .assistant
    else { return false }
    let streamed = squeeze(text)
    return !streamed.isEmpty && squeeze(last.text).hasSuffix(streamed)
  }

  private static func squeeze(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
