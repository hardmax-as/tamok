import Foundation
import TamokProtocol

/// Live typing (TAM-133) for scripted sessions: records every edit with its terminal bytes and keeps the input
/// line, so tests and the E2E see exactly what a real terminal would hold.
extension FixtureSource: LiveDraftSource {
  public func typeLiveDraft(_ edit: LiveDraftEdit, enter: Bool, sessionID: String, instance: UUID) throws {
    let bytes = try LiveDraftInput.bytes(for: edit)
    guard var session = sessions[sessionID], session.terminalInstance == instance else {
      throw LiveDraftRefusal.stale
    }
    // As ZmxSource does, read the screen right before typing: a dialog on it stops the edit.
    guard !session.isPermissionPending, screens[sessionID].map(ScreenDialog.blocksTerminalInput) != true else {
      throw LiveDraftRefusal.waiting
    }
    writes.append(.liveDraft(sessionID: sessionID, deleteCount: edit.deleteCount, text: edit.insert, enter: enter))
    input.append((bytes.isEmpty ? [] : [bytes]) + (enter ? [TerminalText.bytes(for: .enter)] : []))
    inputLines[sessionID] = LiveDraftText.applying(edit, to: inputLines[sessionID] ?? "")
    if enter {
      submit(inputLines.removeValue(forKey: sessionID) ?? "", sessionID: sessionID)
      return
    }
    session.updatedAt = Date()
    save(session)
    changeContinuation.yield()
  }

  /// What the session's input line holds (test helper).
  public func inputLine(sessionID: String) -> String {
    inputLines[sessionID] ?? ""
  }

  /// Text typed on the Mac keyboard (test helper): appended to the input line without going through Tamok.
  public func typeOnMac(_ text: String, sessionID: String) {
    inputLines[sessionID, default: ""] += text
  }

  /// The agent dropped its input line (test helper), as a terminal replaced by a new one would.
  public func clearInputLine(sessionID: String) {
    inputLines[sessionID] = nil
  }

  /// Replaces the session's terminal (test helper): a new instance, an empty input line.
  public func replaceTerminal(sessionID: String, instance: UUID) {
    guard var session = sessions[sessionID] else { return }
    session.terminalInstance = instance
    inputLines[sessionID] = nil
    save(session)
    changeContinuation.yield()
  }

  /// Puts a dialog on the session's screen without a hook (test helper), as an agent would between discoveries.
  public func showScreen(_ screen: String?, sessionID: String) {
    screens[sessionID] = screen
  }
}
