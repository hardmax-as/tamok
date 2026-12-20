import Foundation

// MARK: - Transcript delivery (TAM-179)

/// The host could not send a session's transcript on its subscription: the session has no transcript right now,
/// reading it failed several times in a row, or one read took longer than the host allows. Sent as
/// `ServerFrame.transcriptUnavailable` instead of leaving the app waiting; the host keeps polling and sends a full
/// `transcript` replace as soon as it can read the conversation again. Added in v1 without a version bump: older
/// apps skip the frame as unknown.
///
/// `error.message` is the host's own text and never contains session content.
public struct TranscriptUnavailable: Codable, Equatable, Sendable {
  public var sessionId: String
  public var error: WireError

  public init(sessionId: String, error: WireError) {
    self.sessionId = sessionId
    self.error = error
  }
}
