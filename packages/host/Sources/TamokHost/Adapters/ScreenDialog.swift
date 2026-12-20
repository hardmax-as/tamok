#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import Synchronization
import TamokProtocol

/// A numbered choice dialog read from an agent's terminal screen (`zmx history <name> --screen`): the
/// fallback for prompts no hook reports (TAM-19). The screen is untrusted input: it is capped, parsed with
/// fixed patterns, and nothing in it is executed or followed.
///
/// A dialog counts only when all of these hold (to avoid false positives on numbered lists):
/// - 2–9 options numbered 1, 2, 3, … with no gaps, near the bottom of the screen;
/// - exactly one option carries a selection marker (❯ › ▶; ASCII ">" also starts quoted Markdown);
/// - no agent activity line ("✻ Pondering… (12s · esc to interrupt)", "• Working (3s • …)") is on screen.
public struct ScreenDialog: Equatable, Sendable {
  /// `PermissionRequest.tool` for screen-parsed dialogs.
  public static let toolName = "Screen"
  public static let maxLabelCharacters = 120
  static let maxScreenCharacters = 64 * 1024
  static let scannedLines = 40
  /// At most this many non-empty lines (descriptions, footer, box border) may follow the last option.
  static let maxLinesAfterDialog = 8
  static let markers: Set<Character> = ["❯", "›", "▶"]

  /// The line just above the options, when there is one ("Do you want to proceed?").
  public var question: String?
  public var choices: [String]
  /// The option the marker is on.
  var questionHeader: String?
  var questionLines: String?
  var optionDetails: [String] = []
  public var selectedIndex: Int
  /// A digest of the non-empty lines above the options in the scanned window. While an agent waits on a
  /// dialog this text is still. A second dialog with the same labels usually follows new output.
  public var context = ""
  var completeDetail: String?
  public private(set) var refusalChoice: String?

  /// The same for every dialog with this question and these choices. Not an identity for one appearance.
  public var id: String {
    let text = ([question ?? ""] + choices).joined(separator: "\n")
    return "screen-" + ApprovalEvidence.hash(Data((completeDetail ?? text).utf8))
  }

  static func digest(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  /// Recognizes Claude Code's custom-answer option label across CLI versions.
  static func isCustomOption(_ label: String) -> Bool {
    ["Type something.", "Type something else", "Type something else."].contains(label)
  }

  /// Extracts a question header from Claude Code's checkbox (`☐ Header`) or Ask (`Ask · Header`) line.
  static func extractQuestionHeader(_ line: String) -> String? {
    for prefix in ["☐ ", "□ ", "◻ ", "Ask · "] where line.hasPrefix(prefix) {
      return String(line.dropFirst(prefix.count))
    }
    return nil
  }

  /// Screen-scraped prompts have no agent-issued invocation identity and therefore always keep tool `"Screen"`
  /// so clients allow explicit refusal/deny only unless backed by a verified hook or transcript `tool_use`.
  var verifiedToolName: String {
    Self.toolName
  }

  /// The dialog as the card the app shows for questions. Answered with `.answer(<choice>)`.
  public func permissionRequest(askedAt: Date, id: String? = nil) -> PermissionRequest {
    var preview = "These choices were read from the visible terminal screen."
    var content: PermissionRequest.Question?
    let hasCustom = choices.contains(where: Self.isCustomOption)
    if let header = questionHeader, let body = questionLines, hasCustom {
      let text = ([header, body] + zip(choices, optionDetails).map { "\($0): \($1)" }).joined(separator: "\n\n")
      preview = WireLimits.truncate(text, to: WireLimits.maxTextCharacters)
      if preview == text {
        content = .init(header: header, text: body, descriptions: optionDetails)
      }
    }
    if content == nil, !hasCustom {
      return screenEvidence(askedAt: askedAt, id: id)
    }
    return PermissionRequest(
      id: id ?? self.id, kind: .question, tool: Self.toolName,
      summary: WireLimits.truncate(
        questionLines ?? question ?? "Choose an option",
        to: WireLimits.maxPreviewCharacters
      ),
      detail: preview, choices: choices,
      // A viewport cannot attest to the entire operation, even when all numbered options fit.
      evidenceComplete: false, refusalChoice: refusalChoice, question: content, askedAt: askedAt
    ).withinQuestionBudget()
  }

  private func screenEvidence(askedAt: Date, id: String?) -> PermissionRequest {
    let paged = completeDetail.map { $0.utf8.count > WireLimits.maxTextCharacters } == true
    var request = PermissionRequest(
      id: id ?? self.id,
      kind: .question,
      tool: Self.toolName,
      summary: WireLimits.truncate(question ?? "Choose an option", to: WireLimits.maxPreviewCharacters),
      detail: paged ? "Review the complete dialog." : completeDetail ??
        "Open the live terminal to inspect this request.",
      choices: choices,
      evidenceComplete: completeDetail != nil && !paged,
      refusalChoice: refusalChoice,
      askedAt: askedAt
    )
    if paged, let completeDetail {
      request.pages = ApprovalEvidence(Data(completeDetail.utf8))
    }
    return request
  }

  /// The key that picks the answered choice ("1"…"9"), or nil for anything else.
  public func key(for decision: PermissionDecision, reviewedLiveTerminal: Bool = false) throws -> String? {
    guard case let .answer(text) = decision, let index = choices.firstIndex(of: text) else { return nil }
    if text == refusalChoice {
      return String(index + 1)
    }
    if PermissionRequest.isStandingChoice(text) {
      throw WireError(code: .refused, message: "Standing permissions must be confirmed on the Mac.")
    }
    guard completeDetail != nil || reviewedLiveTerminal else {
      throw WireError(code: .refused, message: "Open the live terminal to inspect and answer this request.")
    }
    return String(index + 1)
  }

  // MARK: Parsing

  private struct Option {
    var line: Int
    var key: Int
    var label: String
    var marked: Bool
  }

  /// Input checks must also recognize a dialog below stale activity output or with a clipped heading.
  static func blocksTerminalInput(_ screen: String) -> Bool {
    if parse(screen, checkingInput: true) != nil {
      return true
    }
    return screen.suffix(maxScreenCharacters).split(separator: "\n").suffix(scannedLines).contains { line in
      let text = clean(line)
      return text == "Press enter to confirm" || text == "Press enter to confirm or esc to cancel"
        || text == "Do you want to proceed?" || text == "Would you like to run the following command?"
    }
  }

  public static func parse(_ screen: String) -> ScreenDialog? {
    parse(screen, checkingInput: false)
  }

  private static func parse(_ screen: String, checkingInput: Bool) -> ScreenDialog? {
    let lines = String(screen.suffix(maxScreenCharacters))
      .replacingOccurrences(of: "\r", with: "")
      .split(separator: "\n", omittingEmptySubsequences: false)
      .suffix(scannedLines)
      .map(clean)
    guard checkingInput || !lines.contains(where: { $0.contains("esc to interrupt") }) else { return nil }
    let options = lines.enumerated().compactMap { option(in: $0.element, at: $0.offset) }
    guard let start = options.lastIndex(where: { $0.key == 1 }) else { return nil }
    let run = Array(options[start...])
    guard (2 ... 9).contains(run.count),
          run.enumerated().allSatisfy({ $0.element.key == $0.offset + 1 }),
          let selected = run.firstIndex(where: \.marked),
          run.count(where: \.marked) == 1
    else { return nil }
    let trailing = lines[(run[run.count - 1].line + 1)...]
    guard trailing.count(where: { !$0.isEmpty }) <= maxLinesAfterDialog else { return nil }
    let above = lines[..<run[0].line].filter { !$0.isEmpty && !isBorder($0) && !isTitledBorder($0) }
    let stableAbove = above.compactMap(stableContextLine)
    let header = stableAbove.lastIndex { Self.extractQuestionHeader($0) != nil }
    let details = run.indices.map { index in
      let end = index + 1 < run.count ? run[index + 1].line : lines.count
      return lines[(run[index].line + 1) ..< end]
        .filter { !$0.isEmpty && !isBorder($0) && !isTitledBorder($0) && !Self.isFooter($0) }
        .joined(separator: " ")
    }
    let refusalChoice = refusal(in: run, question: above.last, lines: lines)
    let completeDetail = refusalChoice == nil ? nil : completeEvidence(screen, options: run.map(\.label))
    guard checkingInput || allowsActivity(
      in: lines, before: run[0].line, trailing: trailing, hasCompleteDetail: completeDetail != nil
    ) else { return nil }
    // A rule-framed subagent prompt (`Bash command · from the general-purpose agent`) stays pinned below the divider
    // while the parent turn keeps printing and ticking above it; anchor its context to its verified dialog body.
    let contextSeed = completeDetail.flatMap { Self.isSubagentDetail($0) ? $0 : nil }
      ?? stableAbove.joined(separator: "\n")
    return ScreenDialog(
      question: above.last.map { WireLimits.truncate($0, to: maxLabelCharacters) },
      choices: run.map { WireLimits.truncate($0.label, to: maxLabelCharacters) },
      questionHeader: header.flatMap { Self.extractQuestionHeader(stableAbove[$0]) },
      questionLines: run.contains { Self.isCustomOption($0.label) }
        ? stableAbove.dropFirst(header.map { $0 + 1 } ?? 0).joined(separator: " ") : nil,
      optionDetails: details,
      selectedIndex: selected,
      context: digest(contextSeed),
      completeDetail: completeDetail,
      refusalChoice: refusalChoice
    )
  }

  /// Recognize the agent's refusal only as a whole option at the end of the dialog.
  /// A wrapped continuation, duplicate label, or unfamiliar prompt cannot authorize a digit.
  private static func refusal(in options: [Option], question: String?, lines: [String]) -> String? {
    guard let last = options.last, options.count(where: { $0.label == last.label }) == 1,
          lines[(last.line + 1)...]
            .allSatisfy({ $0.isEmpty || isBorder($0) || isTitledBorder($0) || isFooter($0) })
    else { return nil }
    switch (options.first?.label, last.label) {
    case ("Yes", "No"), ("Yes", "No, and tell Claude what to do differently (esc)"),
         ("Yes", "Cancel"), ("Yes", "Decline"):
      return question == "Do you want to proceed?" ? last.label : nil
    case ("Yes, proceed (y)", "No, and tell Codex what to do differently (esc)"):
      return last.label
    case ("Allow once", "Deny"), ("Allow once", "No"):
      return last.label
    default: return nil
    }
  }

  /// A line without box-drawing side borders and surrounding spaces.
  private static func clean(_ line: Substring) -> String {
    var text = line.trimmingCharacters(in: .whitespaces)
    for border in ["│", "┃"] {
      if text.hasPrefix(border) {
        text.removeFirst()
      }
      if text.hasSuffix(border) {
        text.removeLast()
      }
    }
    return text.trimmingCharacters(in: .whitespaces)
  }

  static func isBorder(_ line: String) -> Bool {
    !line.isEmpty && line.allSatisfy { "─━═╌╍┄┅╭╮╰╯┌┐└┘├┤ ".contains($0) }
  }

  /// Horizontal status/title dividers used by modern Claude Code (`────────── Session Title ─`).
  static func isTitledBorder(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.count >= 6 else { return false }
    let rules: Set<Character> = ["─", "━", "═"]
    guard trimmed.prefix(4).allSatisfy({ rules.contains($0) }),
          let last = trimmed.last, rules.contains(last)
    else { return false }
    return true
  }

  static func isFooter(_ line: String) -> Bool {
    line.localizedCaseInsensitiveContains("to navigate")
      || line.localizedCaseInsensitiveContains("esc to cancel")
      || line.localizedCaseInsensitiveContains("press enter to confirm")
      || line.localizedCaseInsensitiveContains("enter to select")
      || line.localizedCaseInsensitiveContains("tab to amend")
      || line.localizedCaseInsensitiveContains("ctrl+c to cancel")
  }

  /// Compiled once: a regex literal in a function body is compiled again on every call. `Regex` is not
  /// Sendable, so the shared instance sits behind a lock.
  private static let optionPattern = Mutex(/(?:([❯›▶>])\s*)?([1-9])[.)]\s+(.+)/)

  private static func option(in line: String, at index: Int) -> Option? {
    optionPattern.withLock { pattern in
      guard let match = line.wholeMatch(of: pattern), let key = Int(match.2) else { return nil }
      let marked = match.1.flatMap(\.first).map { markers.contains($0) } ?? false
      let label = String(match.3).trimmingCharacters(in: .whitespaces)
      return Option(line: index, key: key, label: label, marked: marked)
    }
  }

  private static func allowsActivity(
    in lines: [String],
    before firstOptionLine: Int,
    trailing: ArraySlice<String>,
    hasCompleteDetail: Bool
  ) -> Bool {
    let activityIndices = lines.indices.filter { isActivity(lines[$0]) }
    guard !activityIndices.isEmpty else { return true }
    // Background subagents can tick `⏺ Calling … · 4s…` above an active permission dialog without
    // `esc to interrupt`. Reject activity inside/below the options, and require a verified dialog or footer.
    return activityIndices.allSatisfy { $0 < firstOptionLine }
      && (hasCompleteDetail || trailing.contains(where: Self.isFooter))
  }

  /// Compiled once: strips live elapsed-time counters (`· 12s`, `(13s)`) from ticking lines above a dialog.
  private static let trailingElapsedPattern = Mutex(/(?:\s+·\s+|\s+\()\d+[hms](?:\s+\d+[hms])*\)?$/)

  /// Drops live background-command ticker noise and normalizes per-second elapsed counters (`· 12s`, `(13s)`)
  /// plus blinking `⏺` prefixes above a dialog without hiding completed non-timer output lines.
  static func stableContextLine(_ line: String) -> String? {
    if isActivity(line) || line == "(ctrl+b to run in background)" {
      return nil
    }
    let stripped = trailingElapsedPattern.withLock { pattern -> String? in
      guard let match = line.firstMatch(of: pattern) else { return nil }
      var base = String(line[..<match.range.lowerBound]).trimmingCharacters(in: .whitespaces)
      if base.hasPrefix("⏺") {
        base = String(base.dropFirst()).trimmingCharacters(in: .whitespaces)
      }
      return base
    }
    if let stripped {
      return stripped.isEmpty ? nil : stripped
    }
    return line
  }

  static func isSubagentDetail(_ detail: String) -> Bool {
    detail.split(separator: "\n", maxSplits: 1).first?.contains(" · from ") == true
  }

  /// The agent's status line while it works ("✻ Pondering… (12s · esc to interrupt)", "• Working (3s • …)"):
  /// `ScreenActivity.parse`, the same reader the inbox row uses, or any line with "esc to interrupt".
  static func isActivity(_ line: String) -> Bool {
    line.contains("esc to interrupt") || ScreenActivity.parse(line) != nil
  }
}

extension SessionSummary {
  /// A newer hook signal's state (`SessionRegistry.recompute`). A screen-parsed dialog is only the fallback:
  /// the signal replaces it, unless it also says the agent waits (a hold that timed out: the dialog is
  /// then how to answer) or the prompt is a live subagent dialog / OSC 7501 `blocked` terminal still open.
  mutating func applyHookState(_ hookState: SessionState) {
    if hookState == .working, let prompt = pendingPermission,
       prompt.tool == ScreenDialog.toolName || prompt.id.hasPrefix("screen-")
    {
      let programBlocked = if statusSource == .programStatus, case .needsYou = state {
        true
      } else {
        false
      }
      if programBlocked || ScreenDialog.isSubagentDetail(prompt.detail) {
        return
      }
    }
    state = hookState
    statusSource = .hook
    guard let prompt = pendingPermission,
          prompt.tool == ScreenDialog.toolName || prompt.id.hasPrefix("screen-") else { return }
    if case .needsYou = hookState {
      return
    }
    pendingPermission = nil
    capabilities.remove(.answerPermission)
  }
}
