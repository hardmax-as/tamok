import Foundation
import Synchronization
import TamokProtocol

/// `ClientFrame.readTranscriptPage` (TAM-179): one page of older entries, then exactly one `writeResult`. A read:
/// no write gate, no audit, nothing reaches the session. It shares the stored-conversation read limit, and runs
/// beside the connection's other frames because a wide read can take a moment.
extension ClientConnection {
  func readTranscriptPage(requestId: String, sessionId: String, before: String?) {
    let requestId = String(requestId.prefix(128))
    guard conversationLimiter.allow("transcriptPage"), server.pageReads.begin(sessionId) else {
      let error = WireError(code: .rateLimited, message: "Too many reads. Try again in a moment.")
      outbox.yield(.writeResult(requestId: requestId, error: error))
      return
    }
    Self.spawnTranscriptPageRead(
      server: server, outbox: outbox, requestId: requestId, sessionId: sessionId, before: before
    )
  }

  private static func spawnTranscriptPageRead(
    server: HostServer, outbox: Outbox, requestId: String, sessionId: String, before: String?
  ) {
    Task {
      defer { server.pageReads.end(sessionId) }
      do {
        var page = try await server.registry.transcriptPage(sessionID: sessionId, before: before, requestId: requestId)
        if let session = await server.registry.session(sessionId) {
          page.entries = await server.attachments.addFileSizes(
            to: page.entries, session: session, images: server.registry.transcriptImages
          )
        }
        try outbox.yield(.transcriptPage(Self.fitted(page)))
        outbox.yield(.writeResult(requestId: requestId, error: nil))
      } catch {
        outbox.yield(.writeResult(requestId: requestId, error: Self.wireError(error)))
      }
    }
  }

  /// File sizes are added after the page was chosen: the oldest entries go if the frame no longer fits.
  static func fitted(_ original: TranscriptPage, limit: Int = WireLimits.maxFrameBytes) throws -> TranscriptPage {
    var page = original
    while page.entries.count > 1, TranscriptFrameBudget.encodedSize(ServerFrame.transcriptPage(page)) > limit {
      page.entries.removeFirst()
      page.hasEarlier = true
    }
    guard TranscriptFrameBudget.encodedSize(ServerFrame.transcriptPage(page)) > limit else { return page }
    let last = page.entries.first
    page.entries = []
    let budget = limit - TranscriptFrameBudget.encodedSize(ServerFrame.transcriptPage(page))
    guard let last, let fitted = TranscriptFrameBudget.fitted(last, maxBytes: budget) else {
      throw WireError(code: .tooLarge, message: "Earlier message exceeds frame limit.")
    }
    page.entries = [fitted]
    return page
  }
}

/// Shared by every connection. Even a disconnected caller holds its slot until the adapter returns.
final class TranscriptPageReads: Sendable {
  private let sessions = Mutex<Set<String>>([])
  static let limit = 4

  func begin(_ session: String) -> Bool {
    sessions.withLock { $0.count < Self.limit && $0.insert(session).inserted }
  }

  func end(_ session: String) {
    _ = sessions.withLock { $0.remove(session) }
  }
}
