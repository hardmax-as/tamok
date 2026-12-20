import Foundation

/// Follow the bottom of a conversation (TAM-40). One state:
/// - on when the session opens, when the user sends, taps "↓ to bottom", or scrolls back to the bottom;
/// - off only when the user scrolls up (dragging, or momentum after a drag);
/// - while on, every height change (messages, the live card, the keyboard) snaps to the bottom; while
///   off, the position is kept.
public nonisolated struct FollowBottom: Equatable, Sendable {
  /// Within this many points of the bottom counts as at the bottom.
  public static let nearBottom: Double = 40

  public private(set) var isFollowing = true
  private var userIsScrolling = false

  public init() {}

  public var snapsOnHeightChange: Bool {
    isFollowing
  }

  /// The scroll view's phase: true while the user drags or the scroll decelerates after a drag; false
  /// when idle or when the app scrolls programmatically.
  public mutating func userScrolling(_ scrolling: Bool) {
    userIsScrolling = scrolling
  }

  /// Only a user scroll with stable layout changes following. Keyboard and content resizing can happen
  /// during a drag too; they must neither stop following nor pull a reader back to the bottom.
  public mutating func scrolled(distanceFromBottom distance: Double, layoutChanged: Bool = false) {
    guard userIsScrolling, !layoutChanged else {
      return
    }
    isFollowing = distance <= Self.nearBottom
  }

  /// A pane switch brings the same reading mode across to the transcript.
  public mutating func restore(following: Bool) {
    userIsScrolling = false
    isFollowing = following
  }

  /// Opening a session, sending, or "↓ to bottom".
  public mutating func resume() {
    isFollowing = true
  }
}
