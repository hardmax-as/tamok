import Foundation
import TamokClient
import TamokProtocol

/// Live typing (TAM-133, LiveDraft.swift): while the user edits the composer, the draft appears in the session's
/// terminal input line on the Mac, after any text already there. Only Send presses Enter.
///
/// Edits go out only from the user's own changes to the field (or dictation the user started), while it has focus
/// or the user dictates, the app is in the foreground,
/// the host is connected and nothing on the session waits for an answer. Nothing is queued: an edit that cannot go
/// out now is folded into the next one, and nothing is sent after the composer closes.
extension SessionDetailModel {
  enum LiveTypingStatus: Equatable {
    /// Live typing does not apply here: turned off in Settings, or the session cannot take it. As before.
    case off
    /// The draft appears in the Mac terminal as it is typed.
    case live
    /// The first part is in the terminal; Send adds the rest (after a line break, an emoji, or the length limit).
    case partial
    /// Live typing waits and resumes by itself.
    case waiting(String)
    /// Live typing stopped for this draft; Send delivers it as one message.
    case stopped(String)
  }

  /// Settings allow live typing and the host offers it for this session's terminal.
  var offersLiveTyping: Bool {
    liveTypingEnabled && capabilities.contains(.liveDraft) && session?.terminalInstance != nil
  }

  var liveTypingStatus: LiveTypingStatus {
    guard offersLiveTyping else { return .off }
    if case let .stopped(reason) = liveDraft.pause {
      return .stopped(reason)
    }
    guard isLive else { return .waiting("Live typing resumes when the Mac is connected.") }
    guard let session, session.acceptsLiveDraft else {
      return .waiting(
        session?.state == .unknown
          ? "Live typing waits until Tamok can tell what the agent is doing."
          : "The agent is waiting for an answer. Live typing resumes after it."
      )
    }
    if case let .waiting(reason) = liveDraft.pause {
      return .waiting(reason)
    }
    return LiveDraftText.isFullyMirrored(draft) ? .live : .partial
  }

  /// An edit may go out now. Inline dictation counts as focus: the mic button leaves the field unfocused.
  var canMirror: Bool {
    offersLiveTyping && appIsActive && (composerFocused || voiceDictating) && isLive && !isSending
      && !liveDraft.isStopped && session?.acceptsLiveDraft == true && draft.count <= WireLimits.maxComposerCharacters
      && session?.pendingPermission == nil && requiredUpdate == nil
  }

  /// The user tapped the mic: dictated words stream to the terminal as they are recognized. Never presses Enter.
  func beginVoiceDictation() {
    voiceDictating = true
  }

  /// Dictation stopped, was cancelled, or the screen closed: no more dictated edits go out.
  func endVoiceDictation() {
    if voiceDictating {
      voiceDictating = false
    }
  }

  /// A dictation result for the draft. While a permission prompt waits, the draft only changes on the phone.
  func dictateDraft(_ text: String) {
    guard session?.pendingPermission == nil else {
      draft = text
      return
    }
    editDraft(text)
  }

  /// The user changed the composer's text (typing, deleting, paste, dictation, autocorrect, a cursor move and an
  /// edit in the middle). Programmatic changes (Send clearing the field, a template) set `draft` directly.
  func editDraft(_ text: String) {
    guard session?.pendingPermission == nil, text != draft else { return }
    if draftSaveDebounce > .zero {
      deferDraftSave = true
      draft = text
      deferDraftSave = false
      scheduleComposerDraftSave()
    } else {
      draft = text
    }
    syncLiveDraft()
  }

  /// Starts the edit loop unless it runs; a running loop picks up the latest draft.
  func syncLiveDraft() {
    guard liveSync == nil, canMirror, client != nil else { return }
    liveSync = Task { [weak self] in
      await self?.runLiveSync()
      self?.liveSync = nil
    }
  }

  /// The session screen closed: nothing more goes out, not even the rest of a long paste.
  func closeComposer() {
    composerFocused = false
    endVoiceDictation()
    liveSync?.cancel()
    flushComposerDraft()
  }

  /// Waits for the edit loop (tests).
  func settleLiveTyping() async {
    await liveSync?.value
  }

  /// One edit at a time, each with the whole draft, until the terminal shows it or an edit may no longer go out.
  private func runLiveSync() async {
    while !Task.isCancelled, canMirror, let client, let instance = session?.terminalInstance,
          let edit = liveDraft.nextEdit(text: draft, instance: instance)
    {
      guard saveComposerDraft() else {
        liveDraft.fail(edit, error: .notConnected)
        return
      }
      do {
        try await client.liveDraft(edit, sessionId: sessionId)
        liveDraft.confirm(edit)
      } catch {
        liveDraft.fail(edit, error: error)
        return
      }
      if livePacing > .zero {
        try? await Task.sleep(for: livePacing)
      }
    }
  }

  /// Send goes through the host's live draft path when this composer typed into this session's terminal and live
  /// typing still vouches for the draft. It does not depend on the setting, so turning live typing off with text
  /// already in the terminal cannot paste that text a second time.
  var sendsAsLiveDraft: Bool {
    capabilities.contains(.liveDraft) && liveDraft.instance != nil && !liveDraft.isStopped
  }

  /// What Send submits for the live draft: the whole text, and whether the terminal may show part of it already.
  func liveSubmission(text: String) -> (draft: LiveDraft, typed: Bool) {
    (liveDraft.submission(text: text, instance: session?.terminalInstance ?? UUID()), liveDraft.mayHaveTyped)
  }

  /// Send for the live draft: the host completes the input line and presses Enter. The request's ID is
  /// kept across attempts (TAM-182).
  func submitLiveDraft(
    _ submission: LiveDraft, typed: Bool, interrupt: Bool, request: ComposerRequest
  ) async throws(ConnectionError) {
    guard let client else { throw .notConnected }
    do {
      try await client.submitLiveDraft(
        submission, typed: typed, interrupt: interrupt, sessionId: sessionId, request: request
      )
    } catch {
      if case let .server(wire) = error, wire.code == .stalePrompt {
        // The host lost track of what it typed: the next Send delivers the draft as one message.
        liveDraft.stop(wire.message)
      }
      throw error
    }
    liveDraft.reset()
  }
}

/// Where this phone remembers the live typing switch (Settings, TAM-133). On by default.
nonisolated enum LiveTypingSetting {
  static let storageKey = "liveTyping"
}
