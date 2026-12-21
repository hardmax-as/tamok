import Foundation
import Observation
import TamokClient
import TamokProtocol

@Observable
final class OutgoingMessage: Identifiable {
  nonisolated enum State: String, Codable {
    case sending, delivered, unconfirmed, failed

    /// Drafts saved by earlier versions also have `needsAttention`: not sent, for a reason the user could not act on.
    init(from decoder: any Decoder) throws {
      self = try State(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .failed
    }
  }

  let id: String
  let draft: String
  let interrupt: Bool
  var files: [PendingAttachment]
  var paths: [String] = []
  var state = State.sending
  let createdAt: Date
  var sentAt = Date()
  var existingIDs: Set<String>
  var submittedText: String?
  private(set) var requestId = OutgoingMessage.newRequestId()
  /// The conversation the user saw at the tap that started this attempt.
  private(set) var recipient: TextRecipient?
  /// Set while its files upload.
  var upload: UploadProgress?
  /// The file on its way; cancelled when the send's background time ends.
  @ObservationIgnored var uploading: Task<Result<StoredAttachment, ConnectionError>, Never>?
  var expired = false
  var canCheckReceipt = false
  /// Lookups the host answered without knowing the outcome: it is still writing, or it has forgotten the request
  /// (a restart, or many writes since).
  var unknownReceipts = 0
  /// Why it was not sent, or what the host said about it.
  var receiptRefusal: String?
  /// When it became clear that nothing can say whether the message arrived.
  var unknownSince: Date?
  /// The attempt before Send again, which may have arrived.
  var earlierAttempt: EarlierAttempt?
  var liveDraftID: UUID?
  /// First later host transcript entry that already retired ahead of this unresolved send, so the
  /// bubble stays ahead of that echo and preserves send order if it eventually reconciles.
  var followedByHostID: String?

  nonisolated struct EarlierAttempt: Codable, Equatable {
    let requestId: String
    let submittedText: String?
    let sentAt: Date
    let canCheckReceipt: Bool
  }

  static let notSentAgainMessage = "It was not sent again. Check the chat first."

  static let matchWindowBefore: TimeInterval = -5
  static let matchWindowAfter: TimeInterval = 600
  /// Queued messages in a busy agent (e.g. during a long build or test run) can sit in the CLI's input queue
  /// for more than 10 minutes before landing in `transcript.jsonl`. Because `matches(_:)` also requires a new
  /// host entry ID (`!existingIDs.contains(entry.id)`) and exact normalized word equality, matching queued echoes
  /// up to 60 minutes retires them cleanly instead of leaving duplicate outbox bubbles below newer assistant replies.
  static let queuedEchoMatchWindowAfter: TimeInterval = 3600
  /// Minimum age (15 min) before an unmatched non-sending outbox item is pruned once newer host turns
  /// prove the session has moved past the echo match window. A `.delivered` item is also pruned at this age
  /// on its own: the host accepted it, and an echo can no longer fall inside the match window.
  static let staleThreshold: TimeInterval = 900
  /// Age (2 h) after which an `.unconfirmed` item is pruned even in a session that has gone quiet since.
  static let unconfirmedStaleThreshold: TimeInterval = 7200
  /// Age (2 min) after which an unmatched `.delivered` item offers `Dismiss`.
  static let deliveredDismissDelay: TimeInterval = 120
  /// Answers without an outcome before Tamok says that it cannot confirm the message.
  static let maxUnknownReceipts = 3
  /// Age (5 s) after which a message still being sent says so.
  static let slowSendDelay: TimeInterval = 5
  static let expiredMessage = "iOS paused Tamok before this was sent. Retry continues where it stopped."
  static let closedMessage = "Tamok was closed before this was sent. Retry continues where it stopped."

  /// One sentence for the bubble about a message that never reached the session.
  static func notSentReason(_ error: ConnectionError, whileUploading: Bool) -> String {
    switch error {
    case .closed, .timeout, .transport, .notConnected:
      whileUploading ? "The connection was lost during the upload. Retry continues where it stopped." : error.message
    case let .server(wire) where wire.code == .stalePrompt:
      "The session changed before this was sent. Check it, then tap Retry."
    default:
      error.message
    }
  }

  var canRetry: Bool {
    state == .failed
  }

  /// A receipt lookup may still say whether this message arrived.
  var awaitsReceipt: Bool {
    state == .unconfirmed && canCheckReceipt && unknownReceipts < Self.maxUnknownReceipts
  }

  /// Nothing can say whether this message arrived, so sending it again may deliver it twice.
  var isUnknown: Bool {
    state == .unconfirmed && !awaitsReceipt
  }

  func ownsDraft(text: String, files: [PendingAttachment]) -> Bool {
    draft == text && self.files.map(\.id) == files.map(\.id)
  }

  func isRetry(of text: String, files: [PendingAttachment], interrupt: Bool) -> Bool {
    state == .failed && ownsDraft(text: text, files: files) && self.interrupt == interrupt
  }

  func beginAttempt(at now: Date, recipient: TextRecipient? = nil) {
    self.recipient = recipient
    sentAt = now
    submittedText = nil
    state = .sending
    receiptRefusal = nil
    unknownReceipts = 0
    unknownSince = nil
    expired = false
  }

  /// Send again starts: remembers the attempt nobody can confirm.
  func rememberEarlierAttempt() {
    earlierAttempt = EarlierAttempt(
      requestId: requestId, submittedText: submittedText, sentAt: sentAt, canCheckReceipt: canCheckReceipt
    )
  }

  /// Send again did not go out. The earlier attempt may still have arrived, so this is not a message that was not
  /// sent: another one takes the same warning, and the earlier echo can still match.
  func returnToEarlierAttempt(at now: Date) {
    guard let earlier = earlierAttempt else { return }
    requestId = earlier.requestId
    submittedText = earlier.submittedText
    sentAt = earlier.sentAt
    canCheckReceipt = earlier.canCheckReceipt
    unknownReceipts = Self.maxUnknownReceipts
    unknownSince = now
    receiptRefusal = Self.notSentAgainMessage
    state = .unconfirmed
  }

  func restoreRequestId(_ id: String) {
    requestId = id
  }

  func renewRequestId() {
    requestId = Self.newRequestId()
  }

  /// Stops the attempt once iOS ended its background time. Not connected: nothing more went out.
  func continueUnlessExpired() throws(ConnectionError) {
    if expired {
      throw .notConnected
    }
  }

  private static func newRequestId() -> String {
    UUID().uuidString.lowercased()
  }

  init(
    draft: String,
    files: [PendingAttachment],
    interrupt: Bool,
    existingIDs: Set<String>,
    createdAt: Date = .now,
    id: String = UUID().uuidString
  ) {
    self.id = id
    self.createdAt = createdAt
    self.draft = draft
    self.files = files
    self.interrupt = interrupt
    self.existingIDs = existingIDs
  }

  var localReferences: [FileReference] {
    files
      .map { FileReference(path: "local:" + $0.id.uuidString + "/" + $0.name, kind: $0.isImage ? .image : .document) }
  }

  var localFiles: [String: PendingAttachment] {
    Dictionary(zip(localReferences.map(\.path), files), uniquingKeysWith: { first, _ in first })
  }

  var sizes: [String: Int] = [:]

  var entry: TranscriptEntry {
    var entry = TranscriptEntry(id: id, role: .user, text: submittedText ?? draft, timestamp: createdAt)
    entry.fileSizes = sizes
    return entry
  }

  func matches(_ entry: TranscriptEntry) -> Bool {
    let timestamp = entry.timestamp ?? Date()
    guard entry.role == .user, !existingIDs.contains(entry.id),
          let submittedText,
          (Self.matchWindowBefore ... Self.queuedEchoMatchWindowAfter).contains(timestamp.timeIntervalSince(sentAt))
    else { return false }
    if Self.words(entry.text, without: paths) == Self.words(submittedText, without: paths) {
      return true
    }
    guard entry.kind == .queued else { return false }
    return Self.matchesTruncatedQueuePreview(entry.text, submitted: submittedText, without: paths)
  }

  /// True when this non-sending outbox item can no longer match `hostEntries`, or has waited long enough that
  /// keeping it would only trap the reader with a duplicate. Recent (< 15 min) unresolved items are kept.
  /// A message that was not sent, or whose receipt is still to be looked up, never disappears by itself.
  ///
  /// An idle session gets no newer host turn, so age (`now - sentAt`) alone must also retire `.delivered`
  /// (15 min) and `.unconfirmed` (15 min after an agent reply that followed it, otherwise 2 h) items.
  func isStale(hostEntries: [TranscriptEntry], now: Date) -> Bool {
    guard state != .sending, !hostEntries.isEmpty else { return false }
    let age = now.timeIntervalSince(sentAt)
    let timestamps = hostEntries.compactMap(\.timestamp)
    let latestHost = timestamps.max()
    let latestPastWindow = latestHost.map { $0.timeIntervalSince(sentAt) > Self.staleThreshold } ?? false
    let oldestPastWindow = timestamps.min().map { $0.timeIntervalSince(sentAt) > Self.matchWindowAfter } ?? false
    let movedPast = latestPastWindow || oldestPastWindow
    switch state {
    case .sending:
      return false
    case .delivered:
      return age >= Self.staleThreshold || movedPast
    case .unconfirmed:
      if awaitsReceipt {
        return false
      }
      // The user gets time to see that the outcome is unknown, however old the message is by then.
      if let unknownSince, now.timeIntervalSince(unknownSince) < Self.staleThreshold {
        return false
      }
      if age >= Self.unconfirmedStaleThreshold {
        return true
      }
      let repliedAfter = hostEntries.contains { $0.role == .assistant && ($0.timestamp.map { $0 > sentAt } ?? false) }
      let elapsed = max(age, latestHost.map { $0.timeIntervalSince(sentAt) } ?? age)
      return elapsed >= Self.staleThreshold && (movedPast || repliedAfter)
    case .failed:
      return false
    }
  }

  /// An unmatched `.delivered` item offers `Dismiss` once its echo is overdue, so it can never trap the reader.
  func offersDeliveredDismiss(now: Date) -> Bool {
    state == .delivered && now.timeIntervalSince(sentAt) >= Self.deliveredDismissDelay
  }

  /// `agy`'s TUI footer truncates long queued previews with `...` or `…`. Match only a substantial
  /// prefix (`>= 12` normalized characters or `>= 3` words) strictly at the start of `submitted`.
  static func matchesTruncatedQueuePreview(_ preview: String, submitted: String, without paths: [String]) -> Bool {
    let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
    let stem: String
    if trimmed.hasSuffix("...") {
      stem = String(trimmed.dropLast(3))
    } else if trimmed.hasSuffix("…") {
      stem = String(trimmed.dropLast(1))
    } else {
      return false
    }
    let normalizedStem = words(stem, without: paths).joined(separator: " ")
    let normalizedSubmitted = words(submitted, without: paths).joined(separator: " ")
    guard !normalizedStem.isEmpty,
          normalizedStem.count >= 12 || normalizedStem.split(separator: " ").count >= 3
    else { return false }
    return normalizedSubmitted.hasPrefix(normalizedStem)
  }

  /// The words a transcript echo is compared by. Claude Code records a pasted image path as an `[Image #N]`
  /// placeholder instead of the path, so placeholders and this message's own attachment paths (quoted or not) are left
  /// out on both sides. Without this, a message with a photo never reconciled and showed twice.
  static func words(_ text: String, without paths: [String]) -> [String] {
    var text = unwrapUserRequest(text).replacing(pasteTag, with: "")
    for path in paths {
      text = text.replacingOccurrences(of: "\"\(path)\"", with: " ").replacingOccurrences(of: path, with: " ")
    }
    text = text.replacingOccurrences(of: #"\[Image #[0-9]+\]"#, with: " ", options: .regularExpression)
    return text.split(whereSeparator: \.isWhitespace).map(String.init)
  }

  /// Claude Code wraps a pasted message in `<pasted_content id="…">`, and escapes such a tag inside the message itself
  /// as `<\pasted_content …>`. The host unwraps what it shows, so the tag is left out on both sides here.
  private static let pasteTag = /<\\?\/?pasted_content(?: id="[^"]*")?>/

  private static let requestOpen = "<USER_REQUEST>"
  private static let requestClose = "</USER_REQUEST>"
  private static let contextTags: Set<String> = ["ADDITIONAL_METADATA", "USER_SETTINGS_CHANGE"]

  /// Antigravity records a typed message as `<USER_REQUEST>…</USER_REQUEST>` plus context blocks such as
  /// `<ADDITIONAL_METADATA>`. A current host unwraps them; older hosts send them through, so the echo is unwrapped
  /// here too before it is compared. Text without the wrapper keeps everything except known trailing context blocks.
  static func unwrapUserRequest(_ raw: String) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix(requestOpen) else {
      return stripTrailingContextBlocks(text, anyTag: false)
    }
    let body = text.dropFirst(requestOpen.count)
    guard let close = body.range(of: requestClose, options: .backwards) else {
      return stripTrailingContextBlocks(String(body), anyTag: false)
    }
    let inner = String(body[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    let tail = stripTrailingContextBlocks(String(body[close.upperBound...]), anyTag: true)
    return tail.isEmpty ? inner : inner + "\n" + tail
  }

  private static func stripTrailingContextBlocks(_ text: String, anyTag: Bool) -> String {
    var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
    while let tag = trailingClosingTag(result), anyTag || contextTags.contains(tag), tag != "USER_REQUEST" {
      let beforeClose = result.dropLast(tag.count + 3)
      guard let open = beforeClose.range(of: "<\(tag)>", options: .backwards),
            open.lowerBound == beforeClose.startIndex || beforeClose[beforeClose.index(before: open.lowerBound)] == "\n"
      else { break }
      result = String(beforeClose[..<open.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return result
  }

  private static func trailingClosingTag(_ text: String) -> String? {
    guard text.hasSuffix(">"), let start = text.range(of: "</", options: .backwards) else { return nil }
    let name = text[start.upperBound ..< text.index(before: text.endIndex)]
    guard let first = name.first, first.isASCII, first.isUppercase,
          name.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "_") })
    else { return nil }
    return String(name)
  }
}
