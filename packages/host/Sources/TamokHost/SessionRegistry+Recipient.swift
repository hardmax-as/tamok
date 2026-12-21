import Foundation
import Synchronization
import TamokProtocol

/// Set while a source is read to decide who gets a message: it must look at its processes, not at what it saw a moment
/// ago.
enum FreshIdentities {
  @TaskLocal static var required = false
}

extension SessionRegistry {
  /// Runs `send`, which types nothing once another agent, conversation or shell than `recipient` runs in the session.
  /// That is checked here and before each physical write, next to the check for an open prompt or dialog. Without a
  /// recipient the user has the session on screen, and `send` runs as it is.
  nonisolated func whileOpen(
    _ recipient: TextRecipient?, in sessionID: String, send: () async throws -> Void
  ) async throws {
    guard let recipient else { return try await send() }
    try await requireRecipient(recipient, in: sessionID, reload: true)
    let lastReload = Mutex(ContinuousClock.now)
    let check = TerminalInputCheck(registry: self, session: sessionID) { beforeScreen in
      // A long message is many small writes a few milliseconds apart. The source is read again before the first one,
      // before Enter, and now and then in between.
      let reload = beforeScreen && lastReload.withLock { last in
        guard ContinuousClock.now - last > Self.recipientReloadInterval else { return false }
        last = .now
        return true
      }
      try await self.requireRecipient(recipient, in: sessionID, reload: reload)
    }
    try await TerminalInputCheck.$current.withValue(check) { try await send() }
  }

  /// Shorter than the pause between a paste and its Enter in every adapter.
  static let recipientReloadInterval: Duration = .milliseconds(50)

  private func requireRecipient(_ recipient: TextRecipient, in sessionID: String, reload: Bool) async throws {
    if reload {
      await FreshIdentities.$required.withValue(true) { await refreshSource(of: sessionID) }
    }
    if let session = session(sessionID), recipient.isReplaced(in: session) {
      throw TextRecipient.replaced
    }
  }
}
