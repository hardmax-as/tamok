import Foundation
import TamokProtocol

/// Live typing (TAM-133) for zmx sessions running Claude Code or Codex.
extension ZmxSource: LiveDraftSource {
  /// Goes through the checks every zmx write uses: `writableRecord` (the selected generation, input allowed, Codex
  /// re-validated), the verified instance the phone typed into, and one `verifiedTerminal` peer pinned for the whole
  /// edit. Reads the screen immediately before writing and types nothing when a dialog is on it or the screen
  /// cannot be read completely (`plainScreen`). Backspaces and text go as one input; Enter, for Send only, follows
  /// after `enterDelay` on the same peer, after Codex is checked again, as composer messages do.
  public func typeLiveDraft(_ edit: LiveDraftEdit, enter: Bool, sessionID: String, instance: UUID) async throws {
    let bytes = try LiveDraftInput.bytes(for: edit)
    let record: Record
    do {
      record = try await writableRecord(for: sessionID)
    } catch SourceError.readOnly {
      throw LiveDraftRefusal.unsupported
    } catch {
      throw LiveDraftRefusal.stale
    }
    guard record.writable, record.instance == instance else { throw LiveDraftRefusal.stale }
    guard record.takesLiveDraft else { throw LiveDraftRefusal.unsupported }
    let peer: any ZmxInputPeer
    do {
      peer = try await verifiedTerminal(for: record)
    } catch {
      throw LiveDraftRefusal.stale
    }
    if !bytes.isEmpty {
      try await writeUnprompted(Data(bytes.utf8), to: peer, record: record)
    }
    if enter {
      try await submitLiveEdit(on: peer, record: record, wroteEdit: !bytes.isEmpty)
    }
  }

  private func submitLiveEdit(on peer: any ZmxInputPeer, record: Record, wroteEdit: Bool) async throws {
    do {
      if wroteEdit {
        try await Task.sleep(for: configuration.enterDelay)
      }
      try await writeUnprompted(
        Data(TerminalText.bytes(for: .enter).utf8),
        to: peer,
        record: record,
        afterInput: wroteEdit
      )
    } catch where wroteEdit {
      throw DeliveredInput.edit.followedByFailure(error)
    }
  }
}

extension ZmxSource.Record {
  /// Live typing needs what every zmx write needs (a verified instance that allows input) and Claude Code or Codex.
  var takesLiveDraft: Bool {
    writable && allowsInput && match.agent.map { LiveDraftAgents.supports($0.rawValue) } == true
  }
}
