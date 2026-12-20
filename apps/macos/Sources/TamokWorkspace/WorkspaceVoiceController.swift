import AppKit
import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Controls opt-in built-in voice dictation, cancelable auto-send, per-tab hands-free conversation mode, and
/// Read Aloud for Tamok Workspace.
///
/// Inactive (zero audio, zero monitors) until the user turns on **Settings → Voice → Enable built-in voice**.
@Observable
final class WorkspaceVoiceController {
  enum Phase: Equatable {
    case idle, preparing, listening, finishing, countdown, waitingForReply, speaking

    var label: String {
      switch self {
      case .idle: "Ready"
      case .preparing: "Starting mic…"
      case .listening: "Listening"
      case .finishing: "Finishing…"
      case .countdown: "Sending soon…"
      case .waitingForReply: "Waiting for reply…"
      case .speaking: "Reading reply"
      }
    }
  }

  static let barCount = 16

  let settings: WorkspaceVoiceSettings
  @ObservationIgnored let audio: any WorkspaceVoiceAudioClient
  @ObservationIgnored weak var workspace: Workspace?

  var phase: Phase = .idle
  var draft = ""
  var levels: [Float] = Array(repeating: 0.08, count: WorkspaceVoiceController.barCount)
  var countdownRemaining = 0
  var countdownTotal = 3
  var notice: String?
  var errorMessage: String?
  /// Per-tab opt-in hands-free conversation mode (automatically disarms if the user switches tabs).
  var handsFreeTabKey: HostSessionKey?
  var targetTabKey: HostSessionKey?

  @ObservationIgnored var now: () -> Date = Date.init
  @ObservationIgnored var countdownTickDuration: Duration = .seconds(1)
  @ObservationIgnored var endpointCheckInterval: Duration = .milliseconds(200)
  @ObservationIgnored var sendFlushTimeout: Duration = .milliseconds(800)
  @ObservationIgnored var submitEnterDelay: Duration = .milliseconds(80)
  /// Injectable terminal writer so tests verify exact sanitized paste and gated Enter writes.
  @ObservationIgnored var writeToTerminal: ((HostSessionKey, String, Bool) async -> Bool)?

  var generation = UUID()
  var sendImmediatelyOnFinish = false
  var evaluateAutoSendOnFinish = false
  var endpointDetector = WorkspaceVoiceEndpointDetector()
  var listenTask: Task<Void, Never>?
  var timerTask: Task<Void, Never>?
  var timeoutTask: Task<Void, Never>?
  var countdownTask: Task<Void, Never>?
  var replyPollTask: Task<Void, Never>?
  var lastReadEntryBySession: [String: String] = [:]
  var announcedPermissionID: String?

  var isActiveOverlayVisible: Bool {
    phase != .idle || handsFreeTabKey != nil || notice != nil || errorMessage != nil
  }

  var isDictating: Bool {
    [.preparing, .listening, .finishing].contains(phase)
  }

  var isHandsFreeForFocusedTab: Bool {
    guard let key = workspace?.selection else { return false }
    return handsFreeTabKey == key
  }

  init(
    settings: WorkspaceVoiceSettings,
    workspace: Workspace? = nil,
    audio: (any WorkspaceVoiceAudioClient)? = nil
  ) {
    self.settings = settings
    self.workspace = workspace
    self.audio = audio ?? MacVoiceAudioClient()
    self.audio.onInputMuted = { [weak self] muted in
      self?.handleInputMuteChanged(muted)
    }
  }

  func toggleDictation() {
    guard settings.enabled else { return }
    if phase == .listening {
      stopAndInsert()
    } else if phase == .countdown {
      cancelCountdown()
    } else if phase == .speaking {
      stopSpeaking()
    } else {
      startDictation()
    }
  }

  func startDictation() {
    guard settings.enabled, phase != .preparing, phase != .listening, phase != .finishing else { return }
    guard let targetKey = workspace?.selection else {
      errorMessage = "Focus a terminal tab before dictating."
      return
    }
    let context = targetContext(for: targetKey)
    guard context.hasActiveTerminal else {
      errorMessage = "Focus a local terminal tab before dictating."
      return
    }
    if context.pendingPermission {
      notice = "Approval prompt active — voice never approves prompts."
      audio.playCue(.blocked)
      return
    }
    stopAudio()
    targetTabKey = targetKey
    draft = ""
    notice = nil
    errorMessage = nil
    phase = .preparing
    let id = generation
    let language = settings.language
    listenTask = Task {
      do {
        try await audio.authorize(language)
        guard generation == id else { return }
        beginListening(id: id, language: language)
      } catch {
        if generation == id {
          stopAudio()
          errorMessage = error.localizedDescription
        }
      }
    }
  }

  func stopAndInsert() {
    sendImmediatelyOnFinish = false
    evaluateAutoSendOnFinish = false
    finishActiveDictation(timeout: .seconds(2))
  }

  func stopAndSend() {
    guard phase == .listening || phase == .preparing else { return }
    if let key = targetTabKey, targetContext(for: key).pendingPermission {
      notice = "Approval prompt active — voice never approves prompts."
      audio.playCue(.blocked)
      stopAndInsert()
      return
    }
    sendImmediatelyOnFinish = true
    evaluateAutoSendOnFinish = false
    finishActiveDictation(timeout: sendFlushTimeout)
  }

  func cancel() {
    sendImmediatelyOnFinish = false
    evaluateAutoSendOnFinish = false
    draft = ""
    notice = nil
    errorMessage = nil
    handsFreeTabKey = nil
    stopAudio()
  }

  func cancelCountdown() {
    countdownTask?.cancel()
    countdownTask = nil
    countdownRemaining = 0
    if phase == .countdown {
      phase = .idle
      if let key = targetTabKey, !draft.isEmpty {
        let text = WorkspaceVoiceSendGuard.sanitizedTranscript(draft)
        draft = ""
        Task { _ = await deliver(text: text, to: key, submit: false) }
        notice = "Send cancelled — text inserted without pressing Return."
      }
    }
    if handsFreeTabKey != nil {
      handsFreeTabKey = nil
    }
  }

  func sendCountdownNow() {
    guard phase == .countdown else { return }
    countdownTask?.cancel()
    countdownTask = nil
    countdownRemaining = 0
    Task { await commitCountdownSend() }
  }

  func toggleHandsFreeForFocusedTab() {
    guard settings.enabled else { return }
    if handsFreeTabKey != nil {
      handsFreeTabKey = nil
      stopAudio()
      return
    }
    guard let key = workspace?.selection else {
      errorMessage = "Focus an agent tab to enable hands-free mode."
      return
    }
    let context = targetContext(for: key)
    if context.pendingPermission {
      notice = "Resolve the approval prompt before starting hands-free mode."
      audio.playCue(.blocked)
      return
    }
    if context.isPlainShell {
      notice = "Hands-free auto-send is disabled for plain shells — use dictation with manual Return."
      audio.playCue(.blocked)
      return
    }
    handsFreeTabKey = key
    announcedPermissionID = nil
    seedHeardReplies(for: key)
    startReplyWatchIfNeeded()
    startDictation()
  }

  func readLatestReply() {
    guard settings.enabled, let key = workspace?.selection, let entry = latestAssistantEntry(for: key) else {
      notice = "No recent assistant reply available for this tab."
      return
    }
    speakReply(entry.text)
  }

  func stopSpeaking() {
    if phase == .speaking {
      audio.stopSpeaking()
      phase = .idle
    }
  }

  func dismissBanners() {
    notice = nil
    errorMessage = nil
  }

  func handleSelectionChanged() {
    guard let current = workspace?.selection else {
      if phase != .idle {
        cancel()
      }
      return
    }
    if let armed = handsFreeTabKey, armed != current {
      handsFreeTabKey = nil
      stopAudio()
      notice = "Hands-free ended when switching tabs."
    } else if let target = targetTabKey, target != current, isDictating || phase == .countdown {
      cancelCountdown()
      stopAudio()
    }
  }

  func handleInputMuteChanged(_ muted: Bool) {
    guard muted else { return }
    if phase == .countdown {
      cancelCountdown()
    } else if phase == .listening {
      handsFreeTabKey = nil
      stopAndInsert()
    }
  }
}

extension WorkspaceVoiceController {
  func stopAudio() {
    generation = UUID()
    sendImmediatelyOnFinish = false
    evaluateAutoSendOnFinish = false
    listenTask?.cancel()
    timerTask?.cancel()
    timeoutTask?.cancel()
    countdownTask?.cancel()
    listenTask = nil
    timerTask = nil
    timeoutTask = nil
    countdownTask = nil
    countdownRemaining = 0
    levels = Array(repeating: 0.08, count: Self.barCount)
    audio.stopAll()
    phase = .idle
  }
}
