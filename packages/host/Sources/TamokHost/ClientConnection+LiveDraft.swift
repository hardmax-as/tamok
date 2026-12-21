import Foundation
import TamokProtocol

/// Live typing (TAM-133, LiveDraft.swift): edits of the phone's draft typed into the terminal's input line, and
/// Send for such a draft.
extension ClientConnection {
  /// One live edit: its own rate limit (not the 5-per-10-seconds write limit, which typing would exhaust in a
  /// word), the registry's and the source's checks, at most one edit per session at a time, audit entries
  /// without the text (the intent, synced, before anything is typed, and the outcome), and exactly one
  /// `writeResult`. Nothing is typed unless every check passes and the intent is recorded.
  func liveDraftEdit(requestId: String, sessionId: String, draft: LiveDraft) async {
    let requestId = String(requestId.prefix(128))
    let sessionId = String(sessionId.prefix(256))
    let store = server.liveDrafts
    var edit: LiveDraftEdit?
    let result: WireError?
    do {
      try await requirePairedDevice()
      try Self.checkComposer(draft.text)
      await forgetUnpairedOwner(of: sessionId)
      let plan = try await store.begin(draft, device: deviceId, session: sessionId)
      edit = plan.edit
      var reachedSource = false
      do {
        if !plan.edit.isEmpty {
          let target = try await server.registry.liveDraftTarget(sessionId, instance: draft.instance)
          try await requirePairedDevice()
          try await server.audit.recordIntent(liveAuditEntry(sessionId, edit: plan.edit, result: nil))
          reachedSource = true
          try await target.source.typeLiveDraft(
            plan.edit, enter: false, sessionID: target.rawID, instance: draft.instance
          )
        }
        await store.finish(session: sessionId, draft: draft, outcome: .typed)
      } catch {
        let wire = Self.wireError(error)
        let typedNothing = !reachedSource || wire.noSessionInput == true
        await store.finish(session: sessionId, draft: draft, outcome: typedNothing ? .refused : .uncertain)
        throw wire
      }
      result = nil
    } catch {
      result = Self.wireError(error)
    }
    if result != nil || edit?.isEmpty == false {
      await server.audit.recordOutcome(liveAuditEntry(sessionId, edit: edit, result: result))
    }
    outbox.yield(.writeResult(requestId: requestId, error: result))
  }

  /// A live edit's audit entry: the typed byte count and the backspaces, never the text.
  private func liveAuditEntry(_ sessionId: String, edit: LiveDraftEdit?, result: WireError?) -> AuditEntry {
    auditEntry(
      sessionId, .liveDraft, edit?.insert.utf8.count ?? 0, edit.map { "backspaces \($0.deleteCount)" },
      result: result
    )
  }

  /// Send for a live draft: one ordinary write (rate limit, idempotency, audit as `sendText`, one `writeResult`).
  func submitLiveDraft(
    requestId: String, sessionId: String, draft: LiveDraft, typed: Bool, interrupt: Bool,
    recipient: TextRecipient? = nil
  ) async {
    await write(
      requestId: requestId,
      sessionId: sessionId,
      kind: .sendText,
      byteCount: draft.text.utf8.count,
      detail: "live draft"
    ) {
      try Self.checkComposer(draft.text)
      let session = String(sessionId.prefix(256))
      try await self.server.registry.whileOpen(recipient, in: session) {
        try await self.deliverLiveDraft(draft, sessionId: session, typed: typed, interrupt: interrupt)
      }
    }
  }

  /// Makes the input line hold exactly `draft.text` after whatever was there before the draft, then presses Enter.
  ///
  /// - Nothing of the draft in this terminal: today's Send (bracketed paste, then Enter).
  /// - The whole draft is typeable and one edit away: the rest is typed, then Enter.
  /// - Otherwise (a line break, an emoji, a long paste): the draft's typed text is backspaced away, then today's
  ///   Send pastes the whole draft.
  private func deliverLiveDraft(_ draft: LiveDraft, sessionId: String, typed: Bool, interrupt: Bool) async throws {
    let store = server.liveDrafts
    let registry = server.registry
    let mirrored = try await store.beginSubmit(draft, device: deviceId, session: sessionId)
    var remaining = mirrored
    do {
      // The phone saw text typed that the host no longer knows: pasting the draft could put it in twice.
      guard mirrored != nil || !typed else { throw LiveDraftRefusal.lostTrack }
      guard let mirrored, !mirrored.isEmpty, await registry.session(sessionId)?.terminalInstance == draft.instance
      else {
        remaining = nil
        if interrupt {
          try await interruptThenSend(draft.text, sessionId: sessionId)
        } else {
          try await registry.send(text: draft.text, sessionID: sessionId, forReceipt: true)
        }
        await store.endSubmit(session: sessionId, draft: draft, remaining: nil)
        return
      }
      try await afterInterruptIfWorking(interrupt, sessionId: sessionId) {
        let target = try await registry.liveDraftTarget(sessionId, instance: draft.instance)
        try await requirePairedDevice()
        let edit = LiveDraftText.edit(from: mirrored, toward: draft.text)
        let typeable = LiveDraftText.isFullyMirrored(draft.text)
          && LiveDraftText.applying(edit, to: mirrored) == draft.text
        let step = typeable ? edit : LiveDraftEdit(deleteCount: mirrored.unicodeScalars.count, insert: "")
        do {
          try await target.source.typeLiveDraft(
            step,
            enter: typeable,
            sessionID: target.rawID,
            instance: draft.instance
          )
        } catch {
          remaining = Self.remaining(remaining, after: error)
          throw error
        }
        remaining = typeable ? nil : ""
        if !typeable {
          try await sendAfterErasingDraft(draft.text, sessionId: sessionId)
          remaining = nil
        }
        await registry.refreshAfterWrite(sourceID: target.source.id)
      }
      await store.endSubmit(session: sessionId, draft: draft, remaining: nil)
    } catch {
      await store.endSubmit(session: sessionId, draft: draft, remaining: remaining)
      throw error
    }
  }

  private func sendAfterErasingDraft(_ text: String, sessionId: String) async throws {
    do {
      try await requirePairedDevice()
      try await server.registry.send(text: text, sessionID: sessionId)
    } catch {
      throw DeliveredInput.edit.followedByFailure(error)
    }
  }

  /// What the draft still has in the input line after a Send step failed: unchanged after a refusal, unknown
  /// (forget the draft) after a failure mid-write.
  private static func remaining(_ remaining: String?, after error: any Error) -> String? {
    wireError(error).noSessionInput == true ? remaining : nil
  }

  /// A revoked device's draft must not keep another device out of the session for a minute.
  private func forgetUnpairedOwner(of sessionId: String) async {
    guard let owner = await server.liveDrafts.entry(session: sessionId)?.device, owner != deviceId,
          await !server.devices.contains(id: owner)
    else { return }
    await server.liveDrafts.forget(device: owner)
  }
}
