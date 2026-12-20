import Foundation
import TamokProtocol

extension ClientConnection {
  func readCodexConversation(requestId: String, read: CodexConversationRead) async {
    do {
      guard requestId.utf8.count <= 128, read.sessionId.utf8.count <= 256 else { throw SourceError.notSupported }
      guard await server.devices.contains(id: deviceId) else { throw WireError(
        code: .unauthorized,
        message: "Device revoked"
      ) }
      guard conversationLimiter.allow("conversation") else {
        throw WireError(code: .rateLimited, message: "Please wait before refreshing the conversation.")
      }
      let route = try await server.registry.route(for: read.sessionId, needs: [])
      guard let source = route.source as? ZmxSource else { throw SourceError.notSupported }
      var page = try await source.readConversation(read, limit: Self.transcriptLimit)
      page.entries = page.entries.map(SubscriptionStreams.capped)
      func frame() -> ServerFrame {
        .codexConversation(requestId: requestId, page: page)
      }
      while !page.entries.isEmpty, (Self.encode(frame())?.utf8.count ?? .max) > WireLimits.maxFrameBytes {
        page.entries.removeFirst(max(1, page.entries.count / 8))
      }
      guard await server.devices.contains(id: deviceId) else { throw WireError(
        code: .unauthorized,
        message: "Device revoked"
      ) }
      guard await server.registry.session(read.sessionId)?.codexConversationScope == read.scope else {
        throw SourceError.stalePrompt
      }
      outbox.yield(frame())
      outbox.yield(.writeResult(requestId: requestId, error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: String(requestId.prefix(128)), error: Self.wireError(error)))
    }
  }
}
