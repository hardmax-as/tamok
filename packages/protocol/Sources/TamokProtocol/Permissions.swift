import Foundation

// MARK: - Permissions

/// A permission prompt or question from an agent. Shown as a native card; answered only on a tap.
public struct PermissionRequest: Codable, Equatable, Hashable, Identifiable, Sendable {
  public enum Kind: String, Codable, Equatable, Hashable, Sendable {
    /// Tool use approval (run a command, edit a file, fetch a URL).
    case toolUse
    /// A multiple-choice question from the agent (Claude's AskUserQuestion).
    case question
  }

  /// The complete single-question input. Option descriptions follow the order of `choices`.
  public struct Question: Codable, Equatable, Hashable, Sendable {
    public var header: String
    public var text: String
    public var descriptions: [String]
    public var offersChat: Bool
    public init(header: String, text: String, descriptions: [String], offersChat: Bool = false) {
      self.header = header
      self.text = text
      self.descriptions = descriptions
      self.offersChat = offersChat
    }
  }

  public var question: Question?
  public var id: String
  public var kind: Kind
  /// Tool name as the agent reports it ("Bash", "Edit", "AskUserQuestion").
  public var tool: String
  /// One line for the card title, capped.
  public var summary: String
  /// The exact command, diff or question text the user approves, capped.
  public var detail: String
  /// Choices for `.question`; empty for `.toolUse`.
  public var choices: [String]
  /// True when the host included the complete approval evidence. Older hosts omit this field.
  public var evidenceComplete: Bool?
  /// Exact option the host recognizes as declining a terminal permission prompt.
  public var refusalChoice: String?
  /// Present only when the complete evidence must be fetched from this pending callback.
  public var pages: ApprovalEvidence?
  public var requiresMacReview: Bool {
    evidenceComplete != true
  }

  /// Suffix appended to a screen-dialog `permissionId` when the user explicitly answers from the live terminal.
  public static let liveTerminalReviewSuffix = "/screen"

  public var isScreenDialog: Bool {
    kind == .question && tool == "Screen"
  }

  /// Permission ID sent when the user has inspected the live terminal screen and taps an answer there.
  public var liveTerminalReviewedID: String {
    id + Self.liveTerminalReviewSuffix
  }

  /// Standing / blanket permissions (e.g. "don't ask again", "always allow") that a screen-scraped dialog must not
  /// grant automatically; single-use approval ("Yes") remains available.
  public static func isStandingChoice(_ choice: String) -> Bool {
    let lower = choice.lowercased()
    return lower.contains("don't ask again")
      || lower.contains("do not ask again")
      || lower.contains("always allow")
      || lower.contains("allow all edits")
      || lower.contains("allow for this session")
      || lower.contains("approve for this session")
      || lower.contains("allow during this session")
      || lower.contains("never ask again")
  }

  public func permits(
    _ decision: PermissionDecision,
    reviewedDigest: String? = nil,
    reviewedLiveTerminal: Bool = false
  ) -> Bool {
    let complete = !requiresMacReview || (reviewedDigest != nil && pages?.digest == reviewedDigest)
    switch decision {
    case .deny: return true
    case .allow: return kind == .toolUse && complete
    case let .customAnswer(text):
      return !isScreenDialog && kind == .question && question != nil && !requiresMacReview && !text
        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && text.utf8.count <= WireLimits.maxComposerCharacters
    case let .answer(choice):
      guard kind == .question, choices.contains(choice) else { return false }
      if isScreenDialog {
        if choice == refusalChoice {
          return true
        }
        if Self.isStandingChoice(choice) {
          return false
        }
        return complete || reviewedLiveTerminal
      }
      return complete || choice == refusalChoice
    }
  }

  public var askedAt: Date

  public init(
    id: String,
    kind: Kind,
    tool: String,
    summary: String,
    detail: String,
    choices: [String] = [],
    evidenceComplete: Bool? = nil,
    refusalChoice: String? = nil,
    question: Question? = nil,
    askedAt: Date
  ) {
    self.question = question
    self.id = id
    self.kind = kind
    self.tool = tool
    self.summary = summary
    self.detail = detail
    self.choices = choices
    self.evidenceComplete = evidenceComplete
    self.refusalChoice = refusalChoice
    self.askedAt = askedAt
  }
}

public extension SessionSummary {
  /// A timed-out hook or blocked terminal can report the wait without an answerable card.
  var isPermissionPending: Bool {
    pendingPermission != nil || state == .needsYou(reason: .permission)
  }
}

public enum PermissionDecision: Codable, Equatable, Hashable, Sendable {
  case allow
  case deny(message: String?)
  /// Answer to a `.question`: the chosen option text, or free text.
  case answer(String)
  case customAnswer(String)
}
