import Foundation

/// Inline dictation: what the user says goes into the draft, every utterance kept across pauses
/// (`DictationTranscript`), and streams live to the Mac terminal's input line through live typing.
///
/// Sending stays explicit (`confirmAndSendDictation` or the Send button) unless the user opted into
/// Auto-send after dictation or per-session Hands-free mode.
extension VoiceModel {
  func startDictation() {
    let canStart = active || (handsFreeMode && backgroundPlayback && !handsFreePaused)
    guard canStart, detail.canCompose, detail.session?.pendingPermission == nil,
          phase != .preparing, phase != .finishing, phase != .listening else { return }
    let keepSession = handsFreeMode && !handsFreePaused
    if keepSession {
      queue.removeAll()
      message = nil
      autoSendNotice = nil
      stopAudio(keepSession: true)
    } else {
      interrupt()
    }
    preDictationDraft = detail.draft
    phase = .preparing
    let id = generation
    task = Task {
      do {
        try await audio.authorize(language)
        guard generation == id else { return }
        authorized = true
        if active || (handsFreeMode && backgroundPlayback && !handsFreePaused) {
          beginListening()
        }
      } catch {
        if generation == id {
          preDictationDraft = nil
          fail(error)
        }
      }
    }
  }

  /// Stops dictation and keeps the dictated words in the draft for review (never auto-sends).
  func confirmDictation() {
    sendImmediatelyOnFinish = false
    evaluateAutoSendOnFinish = false
    finishActiveDictation(timeoutDuration: .seconds(4))
  }

  /// One-tap Stop & Send (`↑` on the inline dictation bar): flushes the final word and submits unless blocked.
  func confirmAndSendDictation() {
    guard phase == .listening || phase == .preparing else { return }
    guard detail.session?.pendingPermission == nil else {
      autoSendNotice = "Approval required on screen — voice never approves prompts."
      confirmDictation()
      return
    }
    sendImmediatelyOnFinish = true
    evaluateAutoSendOnFinish = false
    finishActiveDictation(timeoutDuration: sendFlushTimeout)
  }

  func finishActiveDictation(timeoutDuration: Duration) {
    guard phase == .listening else {
      if phase == .preparing {
        preDictationDraft = nil
        stopAudio(keepSession: handsFreeMode && !handsFreePaused)
      }
      return
    }
    preDictationDraft = nil
    phase = .finishing
    audio.finishListening()
    let id = generation
    timeout?.cancel()
    timeout = Task {
      do { try await Task.sleep(for: timeoutDuration) } catch { return }
      if generation == id {
        completeDictationAfterFinish()
      }
    }
  }

  /// Puts the draft back as it was before the mic started.
  func cancelDictation() {
    sendImmediatelyOnFinish = false
    evaluateAutoSendOnFinish = false
    let saved = preDictationDraft
    preDictationDraft = nil
    if let saved {
      detail.dictateDraft(saved)
    }
    if handsFreeMode {
      handsFreePaused = true
      stopAudio(keepSession: false)
    } else {
      stopAudio()
    }
  }

  func beginListening() {
    var transcript = DictationTranscript(prefix: detail.draft)
    let id = generation
    levels = Array(repeating: 0.08, count: Self.barCount)
    elapsedSeconds = 0
    endpointDetector = VoiceEndpointDetector(startedAt: now())
    // iOS 26 bluetoothHighQualityRecording adds latency and is restricted in the EU; use it only for opt-in one-shot.
    let useHighQualityBT = autoSendSettings.preferHighQualityAirPods && !handsFreeMode
    do {
      let events = try audio.listen(
        language, contextualStrings: contextualVocabulary, highQualityBluetooth: useHighQualityBT
      )
      phase = .listening
      detail.beginVoiceDictation()
      if handsFreeMode {
        audio.playCue(.listening)
      }
      startListeningTimers(id: id)
      task = Task {
        for await event in events {
          guard generation == id,
                active || (handsFreeMode && backgroundPlayback && !handsFreePaused),
                handle(event, transcript: &transcript)
          else { return }
        }
        if generation == id {
          completeDictationAfterFinish()
        }
      }
    } catch {
      preDictationDraft = nil
      fail(error)
    }
  }

  /// Applies one recognizer event. Returns false when dictation ended.
  private func handle(_ event: VoiceRecognitionEvent, transcript: inout DictationTranscript) -> Bool {
    switch event {
    case let .words(text, final):
      let changed = transcript.update(text, final: final)
      if changed {
        detail.dictateDraft(transcript.text)
        endpointDetector.recordWords(transcript.text, at: now())
      }
      if final {
        if phase == .listening, !sendImmediatelyOnFinish, !evaluateAutoSendOnFinish, shouldAutoEndpoint {
          evaluateAutoSendOnFinish = true
        }
        completeDictationAfterFinish()
        return false
      }
    case let .level(level):
      endpointDetector.recordLevel(level, at: now())
      var next = levels
      if !next.isEmpty {
        next.removeFirst()
        next.append(level)
        levels = next
      }
    case .failed:
      preDictationDraft = nil
      fail(VoiceError(message: "Dictation stopped. Review the draft or try again."))
      return false
    }
    return true
  }

  func completeDictationAfterFinish() {
    let shouldSendNow = sendImmediatelyOnFinish
    let shouldEvaluateAutoSend = evaluateAutoSendOnFinish
    preDictationDraft = nil
    stopAudio(keepSession: handsFreeMode && !handsFreePaused)
    if shouldSendNow {
      submitDictatedDraftNow()
    } else if shouldEvaluateAutoSend {
      evaluateAutoSendAfterDictation()
    }
  }

  private func submitDictatedDraftNow() {
    let trimmed = detail.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, detail.canCompose, detail.canSend, detail.session?.pendingPermission == nil else {
      if detail.session?.pendingPermission != nil {
        autoSendNotice = "Approval required on screen — voice never approves prompts."
        audio.playCue(.blocked)
      }
      return
    }
    audio.playCue(.sent)
    let enterWaiting = handsFreeMode && !handsFreePaused
    Task {
      await detail.send()
      if enterWaiting, handsFreeMode, !handsFreePaused, phase == .ready {
        phase = .waitingForReply
      }
    }
  }

  var shouldAutoEndpoint: Bool {
    autoSendSettings.autoSendAfterDictation || handsFreeMode
  }

  private func startListeningTimers(id: UUID) {
    timerTask?.cancel()
    timerTask = Task {
      var ticks = 0
      while !Task.isCancelled {
        do { try await Task.sleep(for: endpointCheckInterval) } catch { return }
        guard generation == id, phase == .listening else { return }
        ticks += 1
        if ticks % 5 == 0 {
          elapsedSeconds += 1
        }
        checkEndpointing()
      }
    }
  }

  private func checkEndpointing() {
    guard phase == .listening else { return }
    let silenceThreshold = handsFreeMode
      ? max(autoSendSettings.silenceEndpointSeconds, 2.0)
      : autoSendSettings.silenceEndpointSeconds
    let action = endpointDetector.evaluate(
      currentText: detail.draft,
      silenceThreshold: silenceThreshold,
      at: now()
    )
    switch action {
    case .keepListening:
      break
    case .endpoint:
      guard shouldAutoEndpoint else { return }
      sendImmediatelyOnFinish = false
      evaluateAutoSendOnFinish = true
      finishActiveDictation(timeoutDuration: sendFlushTimeout)
    case .stopNoSpeech:
      if handsFreeMode {
        handsFreePaused = true
        autoSendNotice = "No speech detected — tap Resume to keep talking."
      }
      confirmDictation()
    case .stopMaxDuration:
      autoSendNotice = "10-minute recording limit reached — review draft before sending."
      if handsFreeMode {
        handsFreePaused = true
      }
      confirmDictation()
    }
  }

  private var contextualVocabulary: [String] {
    var terms: [String] = [
      "Tamok", "rosta", "Claude", "Codex", "OpenCode", "Gemini", "Tailscale", "TestFlight",
      "worktree", "commit", "push", "rebase", "merge", "diff", "SwiftUI", "Swift", "Xcode",
      "git", "GitHub", "PR", "Linear", "API", "JSON", "SSH", "terminal",
    ]
    if let session = detail.session {
      if let repo = session.repoRoot {
        let name = URL(fileURLWithPath: repo).lastPathComponent
        if !name.isEmpty {
          terms.append(name)
        }
      }
      if let branch = session.branch, !branch.isEmpty {
        terms.append(branch)
      }
      if !session.title.isEmpty {
        terms.append(session.title)
      }
    }
    return terms
  }
}
