import Foundation
import Observation
import TamokProtocol

/// The review comments a user collects on one session's diffs (TAM-247): one per diff line, across every
/// changed file and the Whole PR view. The tray lives with the session's `ChangesModel` and only ever holds text
/// on the phone; `SessionDetailModel.addReviewComments(from:)` moves it into the composer draft when the user
/// taps Add to Reply, and the user still taps Send.
@Observable
final class DiffReviewTray {
  /// Enough for a thorough review. Long notes can still exceed one composer message; Add to Reply then refuses
  /// (`ReviewCommentTransfer.tooLong`) and the comments stay here to trim or copy.
  static let maxComments = 50

  /// Sorted by path, then line, then old before new, so the notes read top to bottom like the diff.
  private(set) var comments: [DiffReviewComment] = []

  var count: Int {
    comments.count
  }

  var isEmpty: Bool {
    comments.isEmpty
  }

  var isFull: Bool {
    comments.count >= Self.maxComments
  }

  /// "1 comment", "3 comments".
  var countLabel: String {
    count == 1 ? "1 comment" : "\(count) comments"
  }

  func comment(at anchor: DiffCommentAnchor) -> DiffReviewComment? {
    comments.first { $0.anchor == anchor }
  }

  /// The comments on one file keyed by line, for drawing them under their lines.
  func commentsByAnchor(path: String) -> [DiffCommentAnchor: DiffReviewComment] {
    let clean = DiffReviewComment.sanitizeSingleLine(path, limit: DiffReviewComment.maxPathCharacters)
    var result: [DiffCommentAnchor: DiffReviewComment] = [:]
    for comment in comments where comment.path == clean {
      result[comment.anchor] = comment
    }
    return result
  }

  /// Adds a comment, or replaces the one with the same id or on the same line. Refuses an empty comment and a
  /// new comment once the tray holds `maxComments`.
  @discardableResult
  func save(_ comment: DiffReviewComment) -> Bool {
    guard !comment.isEmpty else { return false }
    if let index = comments.firstIndex(where: { $0.id == comment.id || $0.anchor == comment.anchor }) {
      comments[index] = comment
      comments.removeAll { $0.id != comment.id && $0.anchor == comment.anchor }
    } else {
      guard !isFull else { return false }
      comments.append(comment)
    }
    comments.sort(by: Self.isOrderedBefore)
    return true
  }

  func remove(id: UUID) {
    comments.removeAll { $0.id == id }
  }

  func clear() {
    comments.removeAll()
  }

  /// The review note exactly as it goes into the composer or onto the clipboard: one Markdown list item per
  /// comment, in diff order.
  func formattedNotes() -> String {
    comments.map(\.formattedMarkdown).joined(separator: "\n")
  }

  private static func isOrderedBefore(_ lhs: DiffReviewComment, _ rhs: DiffReviewComment) -> Bool {
    if lhs.path != rhs.path {
      return lhs.path < rhs.path
    }
    if lhs.startLine != rhs.startLine {
      return lhs.startLine < rhs.startLine
    }
    return lhs.anchor.removed && !rhs.anchor.removed
  }
}

/// What Add to Reply did with the tray's comments.
enum ReviewCommentTransfer: Equatable {
  /// The comments are in the composer draft and the session shows Chat; nothing was sent.
  case added(Int)
  /// The session does not take text from the phone right now; the comments stay in the tray.
  case readOnly
  case empty
  /// The draft plus the comments would exceed one composer message; the comments stay in the tray.
  case tooLong

  var failureMessage: String? {
    switch self {
    case .added, .empty: nil
    case .readOnly: "This session doesn't accept text from the phone right now. Copy the comments instead."
    case .tooLong: "The comments are too long for one reply. Remove some, or copy them instead."
    }
  }
}

extension SessionDetailModel {
  /// Moves the tray's review comments into the composer draft and switches to Chat (TAM-247), after any text the
  /// user already typed. Runs only from an explicit Add to Reply tap; it never sends or types into the session.
  /// The user reviews the draft and taps Send.
  @discardableResult
  func addReviewComments(from tray: DiffReviewTray) -> ReviewCommentTransfer {
    guard canCompose else { return .readOnly }
    let count = tray.count
    let notes = tray.formattedNotes()
    guard count > 0, !notes.isEmpty else { return .empty }
    let next = DiffReviewComment.append(note: notes, to: draft)
    guard next.count <= WireLimits.maxComposerCharacters else { return .tooLong }
    draft = next
    tray.clear()
    changes.openDiff = nil
    mode = .chat
    return .added(count)
  }
}
