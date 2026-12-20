import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Dictation into the composer, opt-in auto-send / AirPods hands-free conversation mode, and Read Aloud for one
/// session.
///
/// Dictation (VoiceModel+Dictation.swift) writes into the draft as the user speaks, and through live typing (TAM-133)
/// into the Mac terminal's input line. Sending stays explicit unless the user taps Stop & Send or opts into Auto-send
/// or per-session Hands-free mode (VoiceModel+HandsFree.swift). Approvals are never sent by voice.
@Observable
final class VoiceModel {
  enum Phase {
    case ready, preparing, listening, finishing, countdown, waitingForReply, speaking, paused

    var status: String {
      switch self {
      case .ready: "Ready to talk"
      case .preparing: "Checking access…"
      case .listening: "Listening"
      case .finishing: "Finishing dictation…"
      case .countdown: "Sending soon…"
      case .waitingForReply: "Waiting for reply…"
      case .speaking: "Reading reply"
      case .paused: "Paused"
      }
    }
  }

  struct QueuedSpeech {
    let text: String
    let language: VoiceLanguage
    let entryId: String?
    /// The voice to read with; nil is Automatic (the best installed voice).
    let voice: String?
  }

  static let barCount = 22

  let detail: SessionDetailModel
  let audio: any VoiceAudio
  let nowPlaying: any VoiceNowPlaying
  let voiceStore: VoiceSelectionStore
  var autoSendSettings: VoiceAutoSendSettings
  var phase: Phase = .ready
  var message: String?
  private(set) var language: VoiceLanguage
  var readAloud: Bool
  /// Per-session opt-in AirPods hands-free conversation mode (never global, resets when leaving the session).
  var handsFreeMode = false
  /// True when hands-free is temporarily paused by the user, an audio interruption, or a safety hold.
  var handsFreePaused = false
  /// Non-nil while hands-free is paused waiting for the user to approve or deny a prompt on screen.
  var handsFreePermissionNotice: String?
  /// Seconds remaining in a cancelable auto-send countdown.
  var countdownRemaining = 0
  /// Total seconds of the current countdown (for progress ring UI).
  var countdownTotal = 3
  /// One-shot explanation shown when auto-send intentionally holds a message in draft for review.
  var autoSendNotice: String?
  var levels: [Float] = Array(repeating: 0.08, count: VoiceModel.barCount)
  var elapsedSeconds = 0
  /// The assistant message being read, for the speaker icon in Chat and the player's "3 of 5".
  var speakingEntryId: String?
  /// The exact spoken text currently playing, used to prevent duplicate re-queueing.
  var speakingText: String?
  /// The start of the text being read, shown in the player.
  var speakingSnippet: String?
  /// The message read last; Previous and Next step from it.
  var lastPlayedEntryId: String?
  private(set) var speechRate: VoiceSpeechRate = .normal
  /// The chosen voice per reading language (`VoiceSelectionStore`), observable for the picker.
  var chosenVoices: [VoiceLanguage: String]
  /// The voice picker sheet (SessionVoiceLifecycle.swift).
  var showsVoicePicker = false
  var active = false
  /// Reading or foreground-armed hands-free continues after the screen locks or the user switches apps.
  var backgroundPlayback = false
  var authorized = false
  var generation = UUID()
  var replies = SpokenReplies()
  var queue: [QueuedSpeech] = []
  var preDictationDraft: String?
  /// Set when the user taps Stop & Send (`↑`) so finishing immediately sends after the final word flushes.
  var sendImmediatelyOnFinish = false
  /// Set when silence endpointing ended dictation so finishing routes through `VoiceSendGuard` + countdown.
  var evaluateAutoSendOnFinish = false
  /// Previous `readAloud` state restored when turning off per-session hands-free mode.
  var readAloudBeforeHandsFree: Bool?
  /// Permission ID already announced aloud in hands-free mode so a prompt is spoken once.
  var announcedPermissionID: String?
  /// Captures the latest silence/cap detector state while listening.
  var endpointDetector = VoiceEndpointDetector()
  /// Injectable clock & intervals so unit tests verify countdowns and endpointing deterministically.
  @ObservationIgnored var now: () -> Date = Date.init
  @ObservationIgnored var countdownTickDuration: Duration = .seconds(1)
  @ObservationIgnored var endpointCheckInterval: Duration = .milliseconds(200)
  @ObservationIgnored var sendFlushTimeout: Duration = .milliseconds(900)
  var task: Task<Void, Never>?
  var timerTask: Task<Void, Never>?
  var timeout: Task<Void, Never>?
  var countdownTask: Task<Void, Never>?

  var isDictating: Bool {
    [.preparing, .listening, .finishing].contains(phase)
  }

  var isCountingDown: Bool {
    phase == .countdown
  }

  var isReadingAloud: Bool {
    phase == .speaking || phase == .paused
  }

  /// Speech may start: the app is in the foreground, or a reading/hands-free session started there continues locked.
  var canPlay: Bool {
    active || backgroundPlayback
  }

  var isPlainShellSession: Bool {
    guard let session = detail.session else { return false }
    return AgentIdentity(session: session).mark == .shell
  }

  var elapsedLabel: String {
    let mins = elapsedSeconds / 60
    let secs = elapsedSeconds % 60
    return String(format: "%d:%02d", mins, secs)
  }

  init(
    detail: SessionDetailModel,
    audio: any VoiceAudio,
    language: VoiceLanguage,
    readAloud: Bool,
    nowPlaying: any VoiceNowPlaying = SilentNowPlaying(),
    voiceStore: VoiceSelectionStore = VoiceSelectionStore(defaults: .standard),
    autoSendSettings: VoiceAutoSendSettings = VoiceAutoSendSettings()
  ) {
    self.detail = detail
    self.audio = audio
    self.language = language
    self.readAloud = readAloud
    self.nowPlaying = nowPlaying
    self.voiceStore = voiceStore
    self.autoSendSettings = autoSendSettings
    chosenVoices = voiceStore.all()
  }

  func foreground(_ active: Bool, background: Bool = false) {
    self.active = active
    if !active {
      if isReadingAloud || (handsFreeMode && !handsFreePaused) {
        backgroundPlayback = true
        return
      }
      if background || phase != .preparing {
        if phase == .listening || phase == .finishing || phase == .countdown {
          preDictationDraft = nil
          cancelCountdownKeepingDraft()
          stopAudio()
        } else {
          interrupt()
        }
      }
    } else {
      backgroundPlayback = false
      if !handsFreeMode {
        rearmAutoRead()
      }
      if authorized, phase == .preparing {
        beginListening()
      }
    }
  }

  func select(_ language: VoiceLanguage) {
    let wasListening = phase == .listening
    if wasListening {
      preDictationDraft = nil
      stopAudio(keepSession: handsFreeMode)
      self.language = language
      startDictation()
      return
    }
    interrupt()
    self.language = language
  }

  func toggleLanguage() {
    select(language.toggled)
  }

  func setReadAloud(_ enabled: Bool) {
    readAloud = enabled
    if enabled {
      rearmAutoRead()
    } else {
      if handsFreeMode {
        setHandsFreeMode(false)
      }
      queue.removeAll()
      if isReadingAloud {
        interrupt()
      }
    }
  }

  /// Everything on screen now is history: auto-read speaks only replies that arrive from here on.
  func rearmAutoRead() {
    replies.rearm(entries: detail.store.transcripts[detail.sessionId])
  }

  func transcriptChanged() {
    let entries = detail.store.transcripts[detail.sessionId]
    let words = replies.update(entries, language: language)
    let mayAutoRead = (active || (handsFreeMode && backgroundPlayback)) && readAloud && !isDictating && !isCountingDown
    guard mayAutoRead, !words.isEmpty else { return }
    let text = words.joined(separator: "\n")
    let detected = SpokenReplies.preferredLanguage(for: text, fallback: language)
    let lastAssistantId = entries?.last(where: SpokenReplies.isSpeakable)?.id
    if isReadingAloud, speakingText == text {
      return
    }
    if queue.contains(where: {
      $0.text == text || (lastAssistantId != nil && $0.entryId == lastAssistantId && $0.text == text)
    }) {
      return
    }
    if phase == .waitingForReply {
      phase = .ready
    }
    queue.append(QueuedSpeech(text: text, language: detected, entryId: lastAssistantId, voice: voice(for: detected)))
    speakNext()
  }

  /// Reads one specific assistant message aloud inside Chat (tapping the same message stops playback).
  func speakMessage(entryId: String, text: String) {
    guard canPlay else { return }
    if isReadingAloud, speakingEntryId == entryId {
      interrupt()
      return
    }
    play(entryId: entryId, text: text)
  }

  func togglePauseSpeaking() {
    switch phase {
    case .speaking:
      audio.pauseSpeaking()
      phase = .paused
    case .paused:
      audio.resumeSpeaking()
      phase = .speaking
    default:
      return
    }
    publishNowPlaying()
  }

  /// The next speed applies from the next message; the current one keeps its speed.
  func cycleSpeechRate() {
    speechRate = speechRate.next
    publishNowPlaying()
  }

  func dismissMessage() {
    message = nil
    autoSendNotice = nil
  }

  /// One-tap inline dictation start; if already listening, confirms and keeps dictated words in the draft.
  func talk() {
    if phase == .listening {
      confirmDictation()
      return
    }
    startDictation()
  }

  func handleAudioInterruption() {
    if handsFreeMode {
      pauseHandsFreeForInterruption()
      return
    }
    if phase == .listening || phase == .finishing || phase == .countdown {
      preDictationDraft = nil
      cancelCountdownKeepingDraft()
      stopAudio()
    } else if phase == .speaking {
      togglePauseSpeaking()
    }
  }

  func handleHeadphonesDisconnected() {
    if handsFreeMode {
      pauseHandsFreeForInterruption()
      return
    }
    if phase == .speaking {
      togglePauseSpeaking()
    }
  }
}

extension VoiceModel {
  func interrupt() {
    queue.removeAll()
    message = nil
    autoSendNotice = nil
    preDictationDraft = nil
    sendImmediatelyOnFinish = false
    evaluateAutoSendOnFinish = false
    countdownTask?.cancel()
    countdownTask = nil
    countdownRemaining = 0
    stopAudio()
  }

  func leave() {
    active = false
    backgroundPlayback = false
    handsFreeMode = false
    handsFreePaused = false
    handsFreePermissionNotice = nil
    announcedPermissionID = nil
    readAloudBeforeHandsFree = nil
    interrupt()
  }

  /// `keepSession` moves between turns/replies without deactivating the audio session, which iOS would not let
  /// Tamok reactivate while the phone is locked.
  func stopAudio(keepSession: Bool = false) {
    let wasReading = isReadingAloud
    generation = UUID()
    authorized = false
    speakingEntryId = nil
    speakingText = nil
    speakingSnippet = nil
    sendImmediatelyOnFinish = false
    evaluateAutoSendOnFinish = false
    task?.cancel()
    timerTask?.cancel()
    timeout?.cancel()
    countdownTask?.cancel()
    task = nil
    timerTask = nil
    timeout = nil
    countdownTask = nil
    countdownRemaining = 0
    elapsedSeconds = 0
    levels = Array(repeating: 0.08, count: Self.barCount)
    detail.endVoiceDictation()
    if keepSession {
      audio.pauseCaptureKeepingSession()
      audio.stopSpeaking()
    } else {
      audio.stop()
      if wasReading {
        nowPlaying.clear()
      }
    }
    phase = .ready
  }

  func fail(_ error: Error) {
    if handsFreeMode {
      handsFreePaused = true
    }
    interrupt()
    message = error.localizedDescription
  }

  static func snippet(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    return line.count > 80 ? String(line.prefix(79)) + "…" : line
  }
}
