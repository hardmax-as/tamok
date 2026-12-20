import Foundation

// MARK: - Load earlier (TAM-179)

/// Older transcript entries on demand. The subscription sends the newest part of a conversation; the chat's "Load
/// earlier messages" asks with `ClientFrame.readTranscriptPage(before:)`, where `before` is the id of the oldest
/// entry the app holds (nil asks for the newest page). The host answers `ServerFrame.transcriptPage`, then exactly
/// one `writeResult` for the request. A read: never rate-limited as a write, never audited, nothing reaches the
/// session. Older hosts answer `writeResult` with `notSupported`, and older apps skip the page as unknown.
///
/// `entries` are oldest first and all older than `before`; the host sends the newest ones that fit one frame, so
/// pages never overlap. `hasEarlier` is false once the start of the transcript, or the most the host reads, is
/// reached. Entries are untrusted session data, capped by the host and again by the app.
public struct TranscriptPage: Codable, Equatable, Sendable {
  public var requestId: String
  public var sessionId: String
  public var before: String?
  public var entries: [TranscriptEntry]
  public var hasEarlier: Bool

  public init(requestId: String, sessionId: String, before: String?, entries: [TranscriptEntry], hasEarlier: Bool) {
    self.requestId = requestId
    self.sessionId = sessionId
    self.before = before
    self.entries = entries
    self.hasEarlier = hasEarlier
  }
}

public extension SessionCapabilities {
  /// The host answers `readTranscriptPage` for this session (TAM-179).
  static let readTranscriptPages = SessionCapabilities(rawValue: 1 << 17)
}
