import TamokClient
import TamokProtocol

extension SessionDetailModel {
  /// Loading, loaded or unavailable (TAM-179).
  var transcriptState: TranscriptBook.State {
    store.transcriptState(for: sessionId)
  }

  /// Monotonic counter incremented when a transcript sync cycle finishes cleanly.
  var transcriptSyncedRevision: UInt64 {
    store.transcriptSyncedRevision(for: sessionId)
  }

  /// True when the chat sync pill applies to the active pane.
  var showsChatSync: Bool {
    mode == .chat && capabilities.contains(.readTranscript) && session?.codexConversationScope == nil
  }

  /// True when the slim offline/reconnecting banner should render above the active pane (Chat, Terminal or Changes),
  /// so a cached screen, transcript or diff is never mistaken for live state.
  var showsConnectionBanner: Bool {
    session?.codexConversationScope == nil && connectionBannerStatus.showsBanner
  }

  /// Current state for the chat's minimalist sync pill and offline/reconnecting banner.
  var chatSyncStatus: ChatSyncStatus {
    ChatSyncStatus.resolve(
      connection: store.connection,
      transcriptState: transcriptState,
      isSyncing: manualSyncHold || store.isTranscriptSyncing(for: sessionId),
      showingUpToDate: showingUpToDate,
      hasCached: !store.transcript(for: sessionId).isEmpty
    )
  }

  /// Connection banner state for the active pane: reuses `chatSyncStatus` on Chat, and surfaces dropped-link
  /// status on Terminal and Changes too so cached screens never silently show "unavailable".
  var connectionBannerStatus: ChatSyncStatus {
    if showsChatSync {
      return chatSyncStatus
    }
    let hasCached: Bool = switch mode {
    case .chat: !store.transcript(for: sessionId).isEmpty
    case .terminal: screen != nil
    case .changes: store.worktreeChanges[sessionId] != nil
    }
    return ChatSyncStatus.resolve(
      connection: store.connection,
      transcriptState: .loaded,
      isSyncing: false,
      showingUpToDate: false,
      hasCached: hasCached
    )
  }

  /// Reconnects the host link (or refreshes the transcript on Chat). Read-only; never writes to the session.
  func retryConnection() async {
    if showsChatSync {
      await refreshTranscript()
    } else {
      await client?.reconnect()
    }
  }

  /// Called when `transcriptSyncedRevision` advances; briefly shows "Up to date" before settling to "Live".
  func noteTranscriptSynced() {
    let revision = store.transcriptSyncedRevision(for: sessionId)
    guard revision != lastSeenSyncRevision else { return }
    lastSeenSyncRevision = revision
    guard store.connection.isLive, store.transcriptState(for: sessionId) == .loaded else { return }
    if manualSyncHold {
      pendingUpToDate = true
      return
    }
    showUpToDateConfirmation()
  }

  func showUpToDateConfirmation() {
    guard store.connection.isLive, store.transcriptState(for: sessionId) == .loaded else { return }
    upToDateTask?.cancel()
    showingUpToDate = true
    let hold = upToDateHold
    upToDateTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: hold)
      guard !Task.isCancelled, let self else { return }
      showingUpToDate = false
    }
  }

  func cancelSyncTimers() {
    upToDateTask?.cancel()
    upToDateTask = nil
    manualSyncTask?.cancel()
    manualSyncTask = nil
    manualSyncHold = false
    pendingUpToDate = false
    showingUpToDate = false
  }

  /// Retry on the chat's error: shows loading again and subscribes again (or reconnects when offline),
  /// which the host answers with a full replace of the transcript. Reads only; nothing reaches the session.
  func retryTranscript() async {
    store.retryTranscript(sessionId)
    if store.connection.isLive {
      await client?.subscribe(sessionId: sessionId)
    } else {
      await client?.reconnect()
    }
  }

  /// User-initiated check for newer messages (tap on the sync indicator or pull-to-refresh).
  /// Reads only; never writes to the session.
  func refreshTranscript() async {
    guard let client else { return }
    if !store.connection.isLive {
      cancelSyncTimers()
      store.beginTranscriptSync(sessionId)
      await client.reconnect()
      return
    }
    switch store.transcriptState(for: sessionId) {
    case .unavailable, .partial:
      await retryTranscript()
      return
    case .loading, .loaded:
      break
    }
    upToDateTask?.cancel()
    upToDateTask = nil
    showingUpToDate = false
    pendingUpToDate = false
    manualSyncTask?.cancel()
    manualSyncHold = true
    let floor = manualSyncFloor
    manualSyncTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: floor)
      guard !Task.isCancelled, let self else { return }
      manualSyncHold = false
      if pendingUpToDate {
        pendingUpToDate = false
        showUpToDateConfirmation()
      }
    }
    store.beginTranscriptSync(sessionId)
    await client.subscribe(sessionId: sessionId)
  }

  /// Pull-to-refresh helper: triggers a read-only sync and waits briefly until the host answers.
  func refreshTranscriptAndWait(timeout: Duration = .seconds(5)) async {
    guard client != nil else { return }
    let before = store.transcriptSyncedRevision(for: sessionId)
    await refreshTranscript()
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !Task.isCancelled, clock.now < deadline {
      if store.transcriptSyncedRevision(for: sessionId) != before {
        break
      }
      if case .unavailable = store.transcriptState(for: sessionId) {
        break
      }
      if case .offline = store.connection {
        break
      }
      if case .unauthorized = store.connection {
        break
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
  }

  /// "Load earlier messages" (TAM-179): offered once the chat has messages and the host can page them.
  var earlierTranscript: TranscriptBook.Earlier {
    guard capabilities.contains(.readTranscriptPages), !store.transcript(for: sessionId).isEmpty else {
      return .exhausted
    }
    return store.earlierTranscript(for: sessionId)
  }

  /// One page of older messages; the outcome shows in `earlierTranscript`. Reads only.
  func loadEarlierTranscript() async {
    try? await client?.loadEarlierTranscript(sessionId: sessionId)
  }
}
