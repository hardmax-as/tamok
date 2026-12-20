import Foundation
import TamokClient
import TamokProtocol

/// Internal capture loop, cancelable countdown, terminal delivery, and Read Aloud reply watch for
/// `WorkspaceVoiceController`.
extension WorkspaceVoiceController {
  func targetContext(for key: HostSessionKey) -> WorkspaceVoiceSendGuard.TargetContext {
    guard let workspace else {
      return .init(hasActiveTerminal: false, isPlainShell: true, pendingPermission: false, state: nil)
    }
    if let shell = workspace.localShell(key) {
      let hasTerminal = workspace.local?.attachment(for: shell.id) != nil
      let liveMark = LocalLiveAgents.shared.mark(for: shell.id) ?? shell.mark
      let loopback = workspace.loopbackSession(for: shell)
      let hostMark = loopback.map { AgentIdentity(session: $0).mark }
      let mark = liveMark ?? hostMark
      let isShell = mark == nil || mark == .shell
      let state = workspace.resolvedLocalState(for: shell)
      let pending = loopback?.pendingPermission != nil || loopback?.isPermissionPending == true
        || isNonInputNeedsYou(state)
      return .init(hasActiveTerminal: hasTerminal, isPlainShell: isShell, pendingPermission: pending, state: state)
    }
    if let host = workspace.host(key.hostId), let session = host.store.sessions[key.sessionId] {
      let mark = AgentIdentity(session: session).mark
      let pending = session.pendingPermission != nil || session.isPermissionPending
        || isNonInputNeedsYou(session.state)
      return .init(
        hasActiveTerminal: host.store.connection.isLive && session.capabilities.contains(.sendText),
        isPlainShell: mark == .shell,
        pendingPermission: pending,
        state: session.state
      )
    }
    return .init(hasActiveTerminal: false, isPlainShell: true, pendingPermission: false, state: nil)
  }

  func beginListening(id: UUID, language: WorkspaceVoiceLanguage) {
    var transcript = WorkspaceDictationTranscript()
    levels = Array(repeating: 0.08, count: Self.barCount)
    endpointDetector = WorkspaceVoiceEndpointDetector(startedAt: now())
    do {
      let stream = try audio.listen(
        language, contextualStrings: contextualVocabulary(), preferBuiltInMic: settings.preferBuiltInMic
      )
      phase = .listening
      audio.playCue(.listening)
      startEndpointTimer(id: id)
      listenTask = Task {
        for await event in stream {
          guard generation == id, handle(event, transcript: &transcript) else { return }
        }
        if generation == id {
          completeAfterFinish()
        }
      }
    } catch {
      stopAudio()
      errorMessage = error.localizedDescription
    }
  }

  private func handle(_ event: WorkspaceVoiceRecognitionEvent, transcript: inout WorkspaceDictationTranscript) -> Bool {
    switch event {
    case let .words(text, final):
      if transcript.update(text, final: final) {
        draft = transcript.text
        endpointDetector.recordWords(transcript.text, at: now())
      }
      if final {
        if phase == .listening, !sendImmediatelyOnFinish, !evaluateAutoSendOnFinish, shouldAutoEndpoint {
          evaluateAutoSendOnFinish = true
        }
        completeAfterFinish()
        return false
      }
    case let .level(level):
      endpointDetector.recordLevel(level, at: now())
      if !levels.isEmpty {
        levels.removeFirst()
        levels.append(level)
      }
    case let .failed(reason):
      stopAudio()
      errorMessage = reason
      return false
    }
    return true
  }

  func finishActiveDictation(timeout: Duration) {
    guard phase == .listening else {
      if phase == .preparing {
        stopAudio()
      }
      return
    }
    phase = .finishing
    audio.finishListening()
    let id = generation
    timeoutTask?.cancel()
    timeoutTask = Task {
      do { try await Task.sleep(for: timeout) } catch { return }
      if generation == id {
        completeAfterFinish()
      }
    }
  }

  private func completeAfterFinish() {
    let sendNow = sendImmediatelyOnFinish
    let autoEvaluate = evaluateAutoSendOnFinish
    let key = targetTabKey
    let captured = WorkspaceVoiceSendGuard.sanitizedTranscript(draft)
    stopAudio()
    guard let key, !captured.isEmpty else { return }
    if sendNow {
      if targetContext(for: key).pendingPermission {
        notice = "Approval prompt active — voice never approves prompts."
        audio.playCue(.blocked)
        return
      }
      draft = ""
      audio.playCue(.sent)
      Task {
        _ = await deliver(text: captured, to: key, submit: true)
        if handsFreeTabKey == key, phase == .idle {
          phase = .waitingForReply
          startReplyWatchIfNeeded()
        }
      }
    } else if autoEvaluate {
      evaluateAutoSend(text: captured, for: key)
    } else {
      draft = ""
      Task { _ = await deliver(text: captured, to: key, submit: false) }
    }
  }

  private func evaluateAutoSend(text: String, for key: HostSessionKey) {
    let decision = WorkspaceVoiceSendGuard.evaluate(text: text, target: targetContext(for: key))
    switch decision {
    case .autoSend:
      draft = text
      targetTabKey = key
      startCountdown()
    case let .holdForReview(reason):
      draft = ""
      notice = reason
      audio.playCue(.blocked)
      if handsFreeTabKey == key {
        handsFreeTabKey = nil
      }
      if !targetContext(for: key).pendingPermission {
        Task { _ = await deliver(text: text, to: key, submit: false) }
      }
    }
  }

  func startCountdown() {
    let total = max(1, settings.countdownSeconds)
    countdownTotal = total
    countdownRemaining = total
    phase = .countdown
    audio.playCue(.countdown)
    let id = generation
    countdownTask?.cancel()
    countdownTask = Task {
      while countdownRemaining > 0 {
        do { try await Task.sleep(for: countdownTickDuration) } catch { return }
        guard generation == id, phase == .countdown else { return }
        countdownRemaining -= 1
      }
      guard generation == id, phase == .countdown else { return }
      await commitCountdownSend()
    }
  }

  func commitCountdownSend() async {
    guard let key = targetTabKey, workspace?.selection == key else {
      phase = .idle
      notice = "Tab changed — auto-send cancelled."
      return
    }
    let text = WorkspaceVoiceSendGuard.sanitizedTranscript(draft)
    let decision = WorkspaceVoiceSendGuard.evaluate(text: text, target: targetContext(for: key))
    guard decision == .autoSend else {
      if case let .holdForReview(reason) = decision {
        notice = reason
      }
      audio.playCue(.blocked)
      phase = .idle
      handsFreeTabKey = nil
      return
    }
    draft = ""
    phase = handsFreeTabKey == key ? .waitingForReply : .idle
    audio.playCue(.sent)
    let ok = await deliver(text: text, to: key, submit: true)
    if ok, handsFreeTabKey == key {
      startReplyWatchIfNeeded()
    }
  }

  func deliver(text: String, to key: HostSessionKey, submit: Bool) async -> Bool {
    guard !text.isEmpty else { return false }
    if let writeToTerminal {
      return await writeToTerminal(key, text, submit)
    }
    guard let workspace, workspace.selection == key else { return false }
    if let shell = workspace.localShell(key), let terminal = workspace.local?.attachment(for: shell.id) {
      let inserted = workspace.insertTextIntoActiveTerminal(text)
      guard inserted else { return false }
      if submit {
        do { try await Task.sleep(for: submitEnterDelay) } catch { return false }
        guard workspace.selection == key, !targetContext(for: key).pendingPermission else { return false }
        terminal.onInput?(Data([0x0D]))
      }
      return true
    }
    if submit, let host = workspace.host(key.hostId), let connection = host.connection {
      guard !targetContext(for: key).pendingPermission else { return false }
      return await (try? connection.sendText(text, sessionId: key.sessionId)) != nil
    }
    return false
  }

  private var shouldAutoEndpoint: Bool {
    settings.autoSend || handsFreeTabKey != nil
  }

  private func startEndpointTimer(id: UUID) {
    timerTask?.cancel()
    timerTask = Task {
      while !Task.isCancelled {
        do { try await Task.sleep(for: endpointCheckInterval) } catch { return }
        guard generation == id, phase == .listening else { return }
        if let key = targetTabKey, targetContext(for: key).pendingPermission {
          notice = "Approval prompt active — voice never approves prompts."
          audio.playCue(.blocked)
          handsFreeTabKey = nil
          stopAudio()
          return
        }
        let threshold = handsFreeTabKey != nil ? max(settings.silenceSeconds, 2.0) : settings.silenceSeconds
        switch endpointDetector.evaluate(currentText: draft, silenceThreshold: threshold, at: now()) {
        case .keepListening:
          break
        case .endpoint:
          guard shouldAutoEndpoint else { continue }
          evaluateAutoSendOnFinish = true
          finishActiveDictation(timeout: sendFlushTimeout)
        case .stopNoSpeech:
          notice = "No speech detected."
          handsFreeTabKey = nil
          stopAudio()
        case .stopMaxDuration:
          notice = "10-minute recording cap reached — inserted without pressing Return."
          handsFreeTabKey = nil
          stopAndInsert()
        }
      }
    }
  }

  func startReplyWatchIfNeeded() {
    guard replyPollTask == nil, settings.enabled, settings.readAloud || handsFreeTabKey != nil else { return }
    replyPollTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self, settings.enabled, settings.readAloud || handsFreeTabKey != nil else {
          self?.replyPollTask = nil
          return
        }
        pollFocusedReplies()
      }
    }
  }

  func pollFocusedReplies() {
    guard let key = handsFreeTabKey ?? workspace?.selection else { return }
    if targetContext(for: key).pendingPermission {
      handlePermissionDuringHandsFree(for: key)
      return
    }
    guard !isDictating, phase != .countdown, phase != .speaking else { return }
    guard let (sessionID, entry) = latestAssistantEntryWithSession(for: key) else { return }
    guard lastReadEntryBySession[sessionID] != entry.id else { return }
    lastReadEntryBySession[sessionID] = entry.id
    speakReply(entry.text)
  }

  private func handlePermissionDuringHandsFree(for key: HostSessionKey) {
    guard handsFreeTabKey == key else { return }
    if isDictating || phase == .countdown {
      stopAudio()
    }
    let permID = resolvedSession(for: key)?.pendingPermission?.id ?? "needs-you"
    guard announcedPermissionID != permID else { return }
    announcedPermissionID = permID
    handsFreeTabKey = nil
    notice = "Approval required on screen — hands-free paused."
    audio.playCue(.blocked)
    let spoken = settings.language == .norwegian
      ? "Agenten trenger godkjenning på skjermen."
      : "Approval required on screen."
    try? audio.speak(spoken, language: settings.language, rate: settings.speechRate) {}
  }

  func speakReply(_ rawText: String) {
    let detected = WorkspaceSpokenReplies.preferredLanguage(for: rawText, fallback: settings.language)
    let spoken = WorkspaceSpokenReplies.spokenText(for: rawText, language: detected)
    guard !spoken.isEmpty else { return }
    phase = .speaking
    let id = generation
    let handsFreeKey = handsFreeTabKey
    do {
      try audio.speak(spoken, language: detected, rate: settings.speechRate) { [weak self] in
        guard let self, generation == id else { return }
        phase = .idle
        if let handsFreeKey, handsFreeTabKey == handsFreeKey, !targetContext(for: handsFreeKey).pendingPermission {
          startDictation()
        }
      }
    } catch {
      phase = .idle
      errorMessage = error.localizedDescription
    }
  }

  func seedHeardReplies(for key: HostSessionKey) {
    if let (sessionID, entry) = latestAssistantEntryWithSession(for: key) {
      lastReadEntryBySession[sessionID] = entry.id
    }
  }

  func latestAssistantEntry(for key: HostSessionKey) -> TranscriptEntry? {
    latestAssistantEntryWithSession(for: key)?.1
  }

  private func latestAssistantEntryWithSession(for key: HostSessionKey) -> (String, TranscriptEntry)? {
    guard let workspace else { return nil }
    if let shell = workspace.localShell(key), let session = workspace.loopbackSession(for: shell) {
      for host in workspace.localHosts {
        if let entry = host.store.transcripts[session.id]?.last(where: WorkspaceSpokenReplies.isSpeakable) {
          return (session.id, entry)
        }
      }
      return nil
    }
    if let host = workspace.host(key.hostId),
       let entry = host.store.transcripts[key.sessionId]?.last(where: WorkspaceSpokenReplies.isSpeakable)
    {
      return (key.sessionId, entry)
    }
    return nil
  }

  private func resolvedSession(for key: HostSessionKey) -> SessionSummary? {
    guard let workspace else { return nil }
    if let shell = workspace.localShell(key) {
      return workspace.loopbackSession(for: shell)
    }
    return workspace.host(key.hostId)?.store.sessions[key.sessionId]
  }

  private func contextualVocabulary() -> [String] {
    var terms = [
      "Tamok", "rosta", "Claude", "Codex", "OpenCode", "Gemini", "Tailscale", "TestFlight",
      "worktree", "commit", "push", "rebase", "merge", "diff", "SwiftUI", "Swift", "Xcode", "git",
    ]
    if let key = targetTabKey, let session = resolvedSession(for: key) {
      if let branch = session.branch, !branch.isEmpty {
        terms.append(branch)
      }
      if !session.title.isEmpty {
        terms.append(session.title)
      }
    }
    return terms
  }

  private func isNonInputNeedsYou(_ state: SessionState?) -> Bool {
    switch state {
    case .needsYou(reason: .input), nil: false
    case .needsYou: true
    default: false
    }
  }
}
