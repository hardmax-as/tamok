import Foundation
import TamokProtocol

/// Keyboard writes from a client (TAM-144). A keeper session takes keys, paste and Stop's text only through its
/// keeper's keyboard grant, for the shell instance the client showed; `ClientConnection` checks the device's grant
/// first. Every other source keeps its own write path, and ignores the instance.
public extension SessionRegistry {
  func send(key: TerminalKey, sessionID: String, instance: UUID?) async throws {
    guard let target = try await keeperKeyboard(sessionID, instance: instance) else {
      return try await send(key: key, sessionID: sessionID)
    }
    try await target.type(TerminalText.bytes(for: key))
    await refresh(sourceID: target.keeper.id)
  }

  func paste(text: String, sessionID: String, instance: UUID?) async throws {
    guard let target = try await keeperKeyboard(sessionID, instance: instance) else {
      return try await paste(text: text, sessionID: sessionID)
    }
    try await target.type(Self.bracketedPaste(text))
    await refresh(sourceID: target.keeper.id)
  }

  /// Stop's text: a bracketed paste, then Enter.
  func send(text: String, sessionID: String, instance: UUID?) async throws {
    guard let target = try await keeperKeyboard(sessionID, instance: instance) else {
      return try await send(text: text, sessionID: sessionID, forReceipt: true)
    }
    try await target.type(Self.bracketedPaste(text), submit: true)
    await refresh(sourceID: target.keeper.id)
  }
}

extension SessionRegistry {
  /// One keeper session's keyboard: its source, raw id and the current shell instance.
  struct KeeperKeyboard {
    let keeper: KeeperSource
    let rawID: String
    let shell: UUID

    func type(_ text: String, submit: Bool = false) async throws {
      try await keeper.type(text, submit: submit, sessionID: rawID, instance: shell)
    }
  }

  /// The keyboard of a keeper session, or nil for a session of any other source (or a keeper using raw input
  /// without an exclusive keyboard terminal instance). Throws for a read-only keeper session, or when the client
  /// showed another shell than the current one.
  func keeperKeyboard(_ sessionID: String, instance: UUID?) async throws -> KeeperKeyboard? {
    guard merged[sessionID]?.source == KeeperSource.sourceID else { return nil }
    try await requireUnpromptedInput(sessionID)
    guard let session = merged[sessionID], session.capabilities.contains(.sendKeys), let route = routes[sessionID],
          let keeper = route.source as? KeeperSource
    else { throw SourceError.notSupported }
    guard let current = session.terminalInstance else {
      return nil
    }
    guard instance == current else { throw SourceError.stalePrompt }
    return KeeperKeyboard(keeper: keeper, rawID: route.rawID, shell: current)
  }

  static func bracketedPaste(_ text: String) -> String {
    "\u{1B}[200~" + text + "\u{1B}[201~"
  }
}
