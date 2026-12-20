import Foundation
import TamokClient
import TamokProtocol

/// Opt-in cancelable auto-send countdown and per-session AirPods hands-free conversation loop.
///
/// Safety invariants:
/// - Always opt-in (default OFF) and per-session for hands-free mode.
/// - Never approves `PermissionRequest` / `ScreenDialog` prompts: pauses listening and announces on-screen approval.
/// - Never auto-submits plain shell commands, < 3 words, or destructive tokens.
extension VoiceModel {
  /// Arms or disarms per-session AirPods hands-free conversation mode (must be armed in foreground).
  func setHandsFreeMode(_ enabled: Bool) {
    if enabled {
      guard active, detail.canCompose else { return }
      if detail.session?.pendingPermission != nil {
        autoSendNotice = "Resolve the approval request on screen before starting hands-free mode."
        audio.playCue(.blocked)
        return
      }
      if isPlainShellSession {
        autoSendNotice = "Hands-free auto-send is disabled for plain shells — use dictation with manual Send."
        audio.playCue(.blocked)
        return
      }
      readAloudBeforeHandsFree = readAloud
      handsFreeMode = true
      handsFreePaused = false
      handsFreePermissionNotice = nil
      announcedPermissionID = nil
      autoSendNotice = nil
      if !readAloud {
        readAloud = true
      }
      rearmAutoRead()
      startDictation()
    } else {
      handsFreeMode = false
      handsFreePaused = false
      handsFreePermissionNotice = nil
      announcedPermissionID = nil
      if let prior = readAloudBeforeHandsFree {
        readAloud = prior
        readAloudBeforeHandsFree = nil
      }
      stopAudio(keepSession: false)
    }
  }

  func pauseHandsFree() {
    guard handsFreeMode else { return }
    handsFreePaused = true
    cancelCountdownKeepingDraft()
    stopAudio(keepSession: false)
  }

  func resumeHandsFree() {
    guard handsFreeMode else { return }
    if detail.session?.pendingPermission != nil {
      autoSendNotice = "Resolve the approval request on screen first."
      audio.playCue(.blocked)
      return
    }
    guard detail.canCompose else { return }
    handsFreePaused = false
    handsFreePermissionNotice = nil
    autoSendNotice = nil
    startDictation()
  }

  /// Interrupts Read Aloud during hands-free mode and reopens the microphone immediately.
  func bargeIn() {
    guard handsFreeMode, isReadingAloud, detail.session?.pendingPermission == nil, detail.canCompose else { return }
    handsFreePaused = false
    queue.removeAll()
    stopAudio(keepSession: true)
    beginListening()
  }

  /// Evaluates `VoiceSendGuard` after silence endpointing and either starts a cancelable countdown or holds for review.
  func evaluateAutoSendAfterDictation() {
    let decision = VoiceSendGuard.evaluate(
      text: detail.draft,
      session: detail.session,
      canCompose: detail.canCompose,
      canSend: detail.canSend,
      isPlainShell: isPlainShellSession
    )
    switch decision {
    case .autoSend:
      startAutoSendCountdown()
    case let .holdForReview(reason):
      autoSendNotice = reason
      audio.playCue(.blocked)
      if handsFreeMode {
        handsFreePaused = true
      }
    }
  }

  func startAutoSendCountdown() {
    let total = max(1, autoSendSettings.countdownSeconds)
    countdownTotal = total
    countdownRemaining = total
    autoSendNotice = nil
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
      await finishAutoSendCountdown()
    }
  }

  func cancelCountdownKeepingDraft() {
    countdownTask?.cancel()
    countdownTask = nil
    countdownRemaining = 0
    if phase == .countdown {
      phase = .ready
    }
    if handsFreeMode {
      handsFreePaused = true
    }
  }

  func sendCountdownNow() {
    guard phase == .countdown else { return }
    countdownTask?.cancel()
    countdownTask = nil
    countdownRemaining = 0
    Task { await finishAutoSendCountdown() }
  }

  private func finishAutoSendCountdown() async {
    let decision = VoiceSendGuard.evaluate(
      text: detail.draft,
      session: detail.session,
      canCompose: detail.canCompose,
      canSend: detail.canSend,
      isPlainShell: isPlainShellSession
    )
    guard decision == .autoSend else {
      if case let .holdForReview(reason) = decision {
        autoSendNotice = reason
      }
      audio.playCue(.blocked)
      phase = .ready
      if handsFreeMode {
        handsFreePaused = true
      }
      return
    }
    let keepHandsFree = handsFreeMode && !handsFreePaused
    phase = keepHandsFree ? .waitingForReply : .ready
    audio.playCue(.sent)
    await detail.send()
    if keepHandsFree, handsFreeMode, !handsFreePaused, phase == .ready {
      phase = .waitingForReply
    }
  }

  /// Hard safety gate observed whenever `detail.session?.pendingPermission` or `state` changes.
  func handleSessionStateChanged() {
    let session = detail.session
    let permission = session?.pendingPermission
    let needsOnScreenApproval = permission != nil
      || session?.isPermissionPending == true
      || (session?.state.isNonInputNeedsYou == true)
    guard needsOnScreenApproval else {
      if handsFreePermissionNotice != nil {
        handsFreePermissionNotice = nil
      }
      return
    }
    if isCountingDown {
      cancelCountdownKeepingDraft()
    }
    if isDictating {
      sendImmediatelyOnFinish = false
      evaluateAutoSendOnFinish = false
      preDictationDraft = nil
      stopAudio(keepSession: handsFreeMode && !handsFreePaused)
    }
    let agent = session.map { AgentIdentity(session: $0).name } ?? "Agent"
    let notice = "\(agent) needs approval on screen."
    autoSendNotice = "Approval required on screen — voice never approves prompts."
    guard handsFreeMode else { return }
    handsFreePaused = true
    handsFreePermissionNotice = notice
    let key = permission?.id ?? "needs-you"
    guard announcedPermissionID != key else { return }
    announcedPermissionID = key
    audio.playCue(.blocked)
    let spoken = language == .norwegian
      ? "\(agent) trenger godkjenning på skjermen."
      : "\(agent) needs your approval on screen."
    queue.removeAll()
    queue.append(QueuedSpeech(text: spoken, language: language, entryId: nil, voice: voice(for: language)))
    if phase == .waitingForReply {
      phase = .ready
    }
    speakNext()
  }

  /// Called when Read Aloud completes its queue while hands-free mode is armed.
  func finishHandsFreePlayback() {
    guard handsFreeMode, !handsFreePaused, handsFreePermissionNotice == nil,
          detail.canCompose, detail.session?.pendingPermission == nil, !isPlainShellSession
    else {
      stopAudio(keepSession: false)
      return
    }
    stopAudio(keepSession: true)
    beginListening()
  }

  /// AirPods Press-to-Mute / system input mute notification: pauses safely, never sends or approves.
  func handleInputMuteChanged(_ muted: Bool) {
    guard muted else { return }
    if isCountingDown {
      cancelCountdownKeepingDraft()
      autoSendNotice = "Muted — send cancelled, draft kept."
    } else if phase == .listening {
      if handsFreeMode {
        pauseHandsFree()
      } else {
        confirmDictation()
      }
    }
  }

  func pauseHandsFreeForInterruption() {
    handsFreePaused = true
    if isCountingDown {
      cancelCountdownKeepingDraft()
    } else if isDictating {
      preDictationDraft = nil
      stopAudio(keepSession: false)
    } else if phase == .speaking {
      togglePauseSpeaking()
    } else {
      stopAudio(keepSession: false)
    }
    autoSendNotice = "Hands-free paused — tap Resume when ready."
  }
}

private extension SessionState {
  var isNonInputNeedsYou: Bool {
    switch self {
    case .needsYou(reason: .input): false
    case .needsYou: true
    default: false
    }
  }
}
