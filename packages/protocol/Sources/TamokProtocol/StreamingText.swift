import Foundation

// MARK: - Streaming reply text (TAM-44)

/// The agent's reply while it is still being written, for the live card: plain text, shown with a caret, and
/// replaced by the transcript's final message. Sent as `ServerFrame.streamingText` on a session subscription
/// whenever it changes; an empty `text` means nothing is streaming. Added in v1 without a version bump: older
/// apps skip the frame as unknown.
///
/// Untrusted session data: plain text only (never Markdown, links or markup), capped by the host and again by
/// the app.
public struct StreamingText: Codable, Equatable, Sendable {
  /// Where the text came from (docs/STACK.md, "Streaming reply text").
  public enum Source: String, Codable, Equatable, Sendable {
    /// Claude Code's `MessageDisplay` hook: the agent's own text, a batch of completed lines at a time.
    case hook
    /// Read off the terminal screen (the fallback), parsed in the app.
    case screen
    /// A source this app version does not know. Decoding never fails on a new value.
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Source(rawValue: raw) ?? .unknown
    }
  }

  public static let maxCharacters = 8 * 1024

  public var sessionId: String
  public var text: String
  public var source: Source
  /// The agent finished this message (its last batch arrived); it stays until the transcript has it.
  public var complete: Bool
  /// Older text was dropped (the cap, or a reply that started before the host saw it): show "…" in front.
  public var truncated: Bool
  public var updatedAt: Date

  /// Keeps the last `maxCharacters` of `text`; cutting marks it `truncated`.
  public init(sessionId: String, text: String, source: Source, complete: Bool, truncated: Bool, updatedAt: Date) {
    self.sessionId = sessionId
    self.source = source
    self.complete = complete
    self.updatedAt = updatedAt
    if text.count > Self.maxCharacters {
      self.text = String(text.suffix(Self.maxCharacters))
      self.truncated = true
    } else {
      self.text = text
      self.truncated = truncated
    }
  }
}
