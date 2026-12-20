import Foundation
import TamokProtocol

/// Live typing (TAM-133): where a phone draft may be typed.
extension SessionRegistry {
  /// The source and raw id to type a live draft into `sessionID`, after checking the merged session: it still takes
  /// live drafts and keys (the same `route(for:needs:)` check as `send(key:)`) on terminal `instance`, nothing on it
  /// waits for an answer (a hook-held or screen-read prompt), and the host is not typing a model switch into it.
  /// Every refusal means nothing was typed.
  func liveDraftTarget(_ sessionID: String, instance: UUID) async throws
    -> (source: any LiveDraftSource, rawID: String)
  {
    // A held permission may have reached the broker before its registry change notification.
    await recompute()
    guard let session = merged[sessionID] else { throw LiveDraftRefusal.stale }
    guard let route = try? route(for: sessionID, needs: [.liveDraft, .sendKeys]),
          LiveDraftAgents.supports(session.agent), let source = route.source as? any LiveDraftSource,
          sources.contains(where: { $0.id == source.id })
    else { throw LiveDraftRefusal.unsupported }
    guard session.terminalInstance == instance else { throw LiveDraftRefusal.stale }
    guard session.acceptsLiveDraft, !modelBusy.contains(sessionID), modelPending[sessionID] == nil else {
      throw LiveDraftRefusal.waiting
    }
    return (source, route.rawID)
  }
}
