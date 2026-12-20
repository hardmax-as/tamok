import Foundation
import TamokProtocol

/// A source that can tell a subscriber when a session's screen changes instead of being polled (TAM-163).
protocol ScreenFollowingSource: SessionSource {
  /// Nil when this session cannot be followed. The caller then polls `screen(sessionID:)`.
  func followScreen(sessionID: String) async -> (any ScreenFollower)?
}

/// One subscriber's view of one screen. Snapshots carry the source's raw session id.
protocol ScreenFollower: Sendable {
  /// The screen when following began.
  func first() async throws -> ScreenSnapshot
  /// The screen after its next change, or nil when `deadline` passes unchanged. However many changes
  /// happen before this call, it returns one snapshot of the latest.
  func next(until deadline: ContinuousClock.Instant) async throws -> ScreenSnapshot?
  func close()
}

extension SessionRegistry {
  func followScreen(sessionID: String) async throws -> (any ScreenFollower)? {
    let route = try route(for: sessionID, needs: .readScreen)
    guard let source = route.source as? any ScreenFollowingSource else { return nil }
    return await source.followScreen(sessionID: route.rawID)
  }

  /// A followed snapshot passes the same route check and model-switch confirmation as a polled one.
  func followed(_ snapshot: ScreenSnapshot, sessionID: String) async throws -> ScreenSnapshot {
    _ = try route(for: sessionID, needs: .readScreen)
    var snapshot = snapshot
    snapshot.sessionId = sessionID
    if modelPending[sessionID] != nil {
      _ = await confirmModelScreen(sessionID, vt: snapshot.vt)
    }
    return snapshot
  }
}
