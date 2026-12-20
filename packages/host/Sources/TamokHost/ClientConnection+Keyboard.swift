import Foundation
import TamokProtocol

extension ClientConnection {
  static let noKeyboardGrant = WireError(
    code: .refused, message: "This device may not type into keeper sessions. Add it to the host's terminal devices.",
    noSessionInput: true
  )

  /// Keyboard input to a keeper session comes from a device in `TAMOK_TERMINAL_DEVICES` (the grant the Mac's
  /// interactive terminal needs, TAM-144), or from any paired device when auto-discovered Rosta raw keys are active
  /// without an exclusive keyboard terminal instance. Other sessions are unchanged.
  func checkKeyboardGrant(_ sessionId: String) async throws {
    guard let session = await server.registry.session(sessionId),
          session.source == KeeperSource.sourceID else { return }
    if server.config.terminalDevices.contains(deviceId) {
      return
    }
    if server.config.keeper?.rawKeys == true, session.terminalInstance == nil {
      return
    }
    throw Self.noKeyboardGrant
  }

  func handleSheetInput(_ input: TerminalSheetInput, requestId: String, sessionId: String, revision: UUID) async {
    let kind: AuditEntry.Kind
    let bytes: Int
    switch input {
    case .key: (kind, bytes) = (.sendKey, 0)
    case let .paste(text): (kind, bytes) = (.paste, text.utf8.count)
    }
    await write(requestId: requestId, sessionId: sessionId, kind: kind, byteCount: bytes) {
      if case let .paste(text) = input {
        try Self.checkComposer(text)
      }
      try await self.checkKeyboardGrant(sessionId)
      try await self.server.registry.sheetInput(input, sessionID: sessionId, revision: revision)
    }
  }

  static func checkComposer(_ text: String) throws {
    guard text.count <= WireLimits.maxComposerCharacters else {
      throw WireError(
        code: .tooLarge, message: "Text is longer than \(WireLimits.maxComposerCharacters) characters",
        noSessionInput: true
      )
    }
  }
}
