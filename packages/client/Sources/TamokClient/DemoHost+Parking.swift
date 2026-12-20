import Foundation
import TamokProtocol

/// Parking in the demo (TAM-138), as a real host keeps it: never touches the session, refused while it needs the user.
extension DemoHost {
  func handleParking(_ frame: ClientFrame) async {
    switch frame {
    case let .parkSession(requestId, sessionId, until):
      guard let session = sessions[sessionId] else {
        await emit(.writeResult(requestId: requestId, error: WireError(code: .unknownSession, message: "Unknown")))
        return
      }
      if case .needsYou = session.state {
        let refusal = WireError(code: .refused, message: "This session needs you. Answer it before parking it.")
        await emit(.writeResult(requestId: requestId, error: refusal))
        return
      }
      await update(sessionId, touch: false) { $0.parking = SessionParking(since: Date(), until: until) }
      await emit(.writeResult(requestId: requestId, error: nil))
    case let .unparkSession(requestId, sessionId):
      if sessions[sessionId]?.parking != nil {
        await update(sessionId, touch: false) { $0.parking = nil }
      }
      await emit(.writeResult(requestId: requestId, error: nil))
    case let .archiveSession(requestId, sessionId):
      await archive(requestId: requestId, sessionId: sessionId)
    case let .renameSession(requestId, sessionId, title):
      await rename(requestId: requestId, sessionId: sessionId, title: title)
    case let .closeSession(requestId, sessionId, force):
      await close(requestId: requestId, sessionId: sessionId, force: force)
    default:
      break
    }
  }

  private func close(requestId: String, sessionId: String, force: Bool) async {
    guard let session = sessions[sessionId] else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .unknownSession, message: "Unknown")))
    }
    let isActive = switch session.state {
    case .working, .needsYou: true
    case .idle, .done, .failed, .unknown: false
    }
    if isActive, !force {
      let refusal = WireError(
        code: .refused,
        message: "This session is active. Confirm interrupting it before closing."
      )
      return await emit(.writeResult(requestId: requestId, error: refusal))
    }
    await removeDemoSession(sessionId)
    await emit(.writeResult(requestId: requestId, error: nil))
  }

  private func rename(requestId: String, sessionId: String, title: String?) async {
    guard let session = sessions[sessionId] else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .unknownSession, message: "Unknown")))
    }
    if originalTitles[sessionId] == nil {
      originalTitles[sessionId] = session.title
    }
    let nextTitle = SessionRename.sanitize(title) ?? originalTitles[sessionId] ?? session.title
    await update(sessionId, touch: false) { $0.title = nextTitle }
    await emit(.writeResult(requestId: requestId, error: nil))
  }

  /// As a real host: refused once the session works or needs the user again.
  private func archive(requestId: String, sessionId: String) async {
    guard let session = sessions[sessionId] else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .unknownSession, message: "Unknown")))
    }
    switch session.state {
    case .working, .needsYou:
      let refusal = WireError(code: .refused, message: "This session is busy again. It was not archived.")
      await emit(.writeResult(requestId: requestId, error: refusal))
    case .idle, .done, .failed, .unknown:
      await update(sessionId, touch: false) { $0.parking = SessionParking(since: Date(), until: nil) }
      await emit(.writeResult(requestId: requestId, error: nil))
    }
  }
}
