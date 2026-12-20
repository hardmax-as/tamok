import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

private final class HandsFreeTestVoiceAudio: VoiceAudio {
  var active = false
  var highQualityRequests: [Bool] = []
  var keepRecordingSpeechFlags: [Bool] = []
  var pauseKeepingSessionCount = 0
  var cues: [VoiceAudioCue] = []
  var spoken: [String] = []
  var output: AsyncStream<VoiceRecognitionEvent>.Continuation?
  var didSpeak: (() -> Void)?

  func authorize(_: VoiceLanguage) async throws {}

  func listen(_: VoiceLanguage) throws -> AsyncStream<VoiceRecognitionEvent> {
    try listen(.english, contextualStrings: [], highQualityBluetooth: false)
  }

  func listen(
    _: VoiceLanguage,
    contextualStrings _: [String],
    highQualityBluetooth: Bool
  ) throws -> AsyncStream<VoiceRecognitionEvent> {
    active = true
    highQualityRequests.append(highQualityBluetooth)
    let pair = AsyncStream<VoiceRecognitionEvent>.makeStream()
    output = pair.continuation
    return pair.stream
  }

  func finishListening() {}

  func pauseCaptureKeepingSession() {
    pauseKeepingSessionCount += 1
    output?.finish()
    output = nil
  }

  func speak(_ text: String, language: VoiceLanguage, finished: @escaping () -> Void) throws {
    try speak(text, options: VoiceSpeakOptions(language: language), finished: finished)
  }

  func speak(_ text: String, options: VoiceSpeakOptions, finished: @escaping () -> Void) throws {
    active = true
    keepRecordingSpeechFlags.append(options.keepRecordingSession)
    spoken.append(text)
    didSpeak = finished
  }

  func stopSpeaking() {
    didSpeak = nil
  }

  func playCue(_ cue: VoiceAudioCue) {
    cues.append(cue)
  }

  func stop() {
    active = false
    output?.finish()
    output = nil
    didSpeak = nil
  }
}

@Suite(.timeLimit(.minutes(5)))
struct VoiceAutoSendPolicyTests {
  @Test func autoSendSettingsDefaultOffAndRoundTripSafely() {
    let suite = "tamok.test.voice.autosend." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    let initial = VoiceAutoSendSettings.load(from: defaults)
    #expect(!initial.autoSendAfterDictation)
    #expect(initial.countdownSeconds == 3)
    #expect(initial.silenceEndpointSeconds == 1.8)
    #expect(!initial.preferHighQualityAirPods)

    let custom = VoiceAutoSendSettings(
      autoSendAfterDictation: true, countdownSeconds: 5, silenceEndpointSeconds: 2.5, preferHighQualityAirPods: true
    )
    custom.save(to: defaults)
    let reloaded = VoiceAutoSendSettings.load(from: defaults)
    #expect(reloaded == custom)
    #expect(VoiceAutoSendSettings.clampedCountdown(99) == 3)
    #expect(VoiceAutoSendSettings.clampedSilence(2.4) == 2.5)
  }

  @Test func sendGuardEnforcesPermissionsShellWordFloorRiskAndCancelPhrases() {
    let idleSession = SessionSummary(
      id: "s1", title: "Fix parser", agent: "claude", source: "zmx", cwd: nil,
      state: .idle, statusSource: .hook, updatedAt: Date(), capabilities: [.sendText]
    )
    #expect(
      VoiceSendGuard.evaluate(text: "Run the unit tests", session: idleSession, canCompose: true, canSend: true)
        == .autoSend
    )

    // Short message (< 3 words) stays in draft.
    if case .holdForReview = VoiceSendGuard.evaluate(
      text: "Run tests", session: idleSession, canCompose: true, canSend: true
    ) {} else {
      Issue.record("Expected < 3 words to be held for review")
    }

    // Plain shell never auto-sends.
    if case .holdForReview = VoiceSendGuard.evaluate(
      text: "List all files in directory", session: idleSession, canCompose: true, canSend: true, isPlainShell: true
    ) {} else {
      Issue.record("Expected plain shell to be held for review")
    }

    // Working and failed sessions stay in draft for manual Send.
    var working = idleSession
    working.state = .working
    if case .holdForReview = VoiceSendGuard.evaluate(
      text: "Check the logs when ready", session: working, canCompose: true, canSend: true
    ) {} else {
      Issue.record("Expected working session to hold for manual Send")
    }

    // Pending permission is a hard block.
    var waiting = idleSession
    waiting.pendingPermission = PermissionRequest(
      id: "p1", kind: .toolUse, tool: "Bash", summary: "Run command", detail: "rm -rf /tmp/x", askedAt: .now
    )
    if case .holdForReview = VoiceSendGuard.evaluate(
      text: "Yes go ahead and run it", session: waiting, canCompose: true, canSend: true
    ) {} else {
      Issue.record("Expected pending permission to block auto-send")
    }
  }

  @Test func sendGuardHoldsRiskyTokensAndCancelPhrases() {
    let idleSession = SessionSummary(
      id: "s1", title: "Fix parser", agent: "claude", source: "zmx", cwd: nil,
      state: .idle, statusSource: .hook, updatedAt: Date(), capabilities: [.sendText]
    )
    // Risky command tokens stay in draft.
    for risky in [
      "Please run rm -rf build now",
      "Do a git push --force to origin",
      "Slett hele testdatabasen nå",
      "Run sudo reboot right now",
    ] {
      if case .holdForReview = VoiceSendGuard.evaluate(
        text: risky, session: idleSession, canCompose: true, canSend: true
      ) {} else {
        Issue.record("Expected risky phrase to hold: \(risky)")
      }
    }

    // Spoken cancel phrases abort auto-send.
    for cancelled in [
      "Refactor the router wait",
      "Fix the tests avbryt",
      "Add logging never mind",
    ] {
      if case .holdForReview = VoiceSendGuard.evaluate(
        text: cancelled, session: idleSession, canCompose: true, canSend: true
      ) {} else {
        Issue.record("Expected cancel phrase to hold: \(cancelled)")
      }
    }
  }

  @Test func endpointDetectorExtendsThinkingPausesAndEnforcesCaps() {
    let start = Date(timeIntervalSince1970: 1000)
    var detector = VoiceEndpointDetector(startedAt: start)
    #expect(detector
      .evaluate(currentText: "", silenceThreshold: 1.8, at: start.addingTimeInterval(10)) == .keepListening)
    #expect(detector
      .evaluate(currentText: "", silenceThreshold: 1.8, at: start.addingTimeInterval(60)) == .stopNoSpeech)

    detector.recordWords("Refactor the parser and", at: start.addingTimeInterval(2))
    // 1.9 s after trailing "and": must NOT cut off yet (1.8 + 0.8 = 2.6 s).
    #expect(
      detector.evaluate(
        currentText: "Refactor the parser and",
        silenceThreshold: 1.8,
        at: start.addingTimeInterval(3.9)
      )
        == .keepListening
    )
    // 2.7 s after trailing "and": now endpoints.
    #expect(
      detector.evaluate(
        currentText: "Refactor the parser and",
        silenceThreshold: 1.8,
        at: start.addingTimeInterval(4.7)
      )
        == .endpoint
    )
    // Completed phrase endpoints at base 1.8 s.
    detector.recordWords("Refactor the parser now.", at: start.addingTimeInterval(5))
    #expect(
      detector.evaluate(
        currentText: "Refactor the parser now.", silenceThreshold: 1.8, at: start.addingTimeInterval(6.9)
      ) == .endpoint
    )
    // Adaptive noise floor handles steady cafe noise without getting stuck listening.
    var noisy = VoiceEndpointDetector(startedAt: start)
    for i in 0 ..< 12 {
      noisy.recordLevel(0.35, at: start.addingTimeInterval(Double(i) * 0.05))
    }
    #expect(noisy.effectiveSpeechThreshold >= 0.45)
    noisy.recordWords("Summarize the recent git commits", at: start.addingTimeInterval(1.0))
    noisy.recordLevel(0.35, at: start.addingTimeInterval(2.0))
    #expect(
      noisy.evaluate(
        currentText: "Summarize the recent git commits", silenceThreshold: 1.8, at: start.addingTimeInterval(3.0)
      ) == .endpoint
    )

    // 10-minute safety cap.
    #expect(
      detector.evaluate(
        currentText: "Still speaking", silenceThreshold: 1.8, at: start.addingTimeInterval(600)
      ) == .stopMaxDuration
    )
  }
}

@Suite(.timeLimit(.minutes(5)))
struct VoiceAutoSendAndHandsFreeTests {
  @Test func stopAndSendSubmitsImmediatelyWhileDoneKeepsDraft() async throws {
    let (detail, client) = LiveTypingModelTests().make()
    let audio = HandsFreeTestVoiceAudio()
    let voice = VoiceModel(
      detail: detail, audio: audio, language: .english, readAloud: false,
      autoSendSettings: VoiceAutoSendSettings(autoSendAfterDictation: true)
    )
    voice.sendFlushTimeout = .milliseconds(30)
    voice.foreground(true)

    // Explicit Done (`✓`) ALWAYS keeps text in draft even when auto-send is ON.
    voice.startDictation()
    try await wait { voice.phase == .listening }
    audio.output?.yield(.words("Keep this text in draft", final: false))
    try await wait { detail.draft == "Keep this text in draft" }
    voice.confirmDictation()
    audio.output?.yield(.words("Keep this text in draft.", final: true))
    try await wait { voice.phase == .ready }
    #expect(detail.draft == "Keep this text in draft.")
    #expect(sentCount(client) == 0)

    // Explicit Stop & Send (`↑`) submits immediately on finish.
    detail.draft = ""
    voice.startDictation()
    try await wait { voice.phase == .listening }
    audio.output?.yield(.words("Run the suite now", final: false))
    try await wait { detail.draft == "Run the suite now" }
    voice.confirmAndSendDictation()
    audio.output?.yield(.words("Run the suite now.", final: true))
    try await wait { sentCount(client) == 1 }
    #expect(audio.cues.contains(.sent))
  }

  @Test func autoSendCountdownCanCancelAndSubmitsWhenAllowed() async throws {
    let (detail, client) = LiveTypingModelTests().make()
    let audio = HandsFreeTestVoiceAudio()
    var clock = Date(timeIntervalSince1970: 2000)
    let voice = VoiceModel(
      detail: detail, audio: audio, language: .english, readAloud: false,
      autoSendSettings: VoiceAutoSendSettings(autoSendAfterDictation: true, countdownSeconds: 2)
    )
    voice.now = { clock }
    voice.countdownTickDuration = .milliseconds(25)
    voice.endpointCheckInterval = .milliseconds(15)
    voice.sendFlushTimeout = .milliseconds(25)
    voice.foreground(true)

    // Cancel during countdown keeps draft unsent.
    voice.startDictation()
    try await wait { voice.phase == .listening }
    audio.output?.yield(.words("Check the failing unit test", final: false))
    try await wait { detail.draft == "Check the failing unit test" }
    clock = clock.addingTimeInterval(2.5)
    try await wait { voice.phase == .countdown }
    voice.cancelCountdownKeepingDraft()
    #expect(voice.phase == .ready)
    #expect(detail.draft == "Check the failing unit test")
    #expect(sentCount(client) == 0)

    // Letting countdown finish submits once.
    voice.startAutoSendCountdown()
    try await wait { sentCount(client) == 1 }
    #expect(voice.phase == .ready)
  }

  @Test func handsFreeLoopSpeaksReplyReopensMicAndHardBlocksPermissions() async throws {
    let (detail, client) = LiveTypingModelTests().make()
    detail.store.apply(.transcript(sessionId: detail.sessionId, entries: [], replace: true))
    let audio = HandsFreeTestVoiceAudio()
    var clock = Date(timeIntervalSince1970: 3000)
    let voice = VoiceModel(
      detail: detail, audio: audio, language: .english, readAloud: false,
      autoSendSettings: VoiceAutoSendSettings(
        autoSendAfterDictation: false, countdownSeconds: 2, silenceEndpointSeconds: 1.8, preferHighQualityAirPods: true
      )
    )
    voice.now = { clock }
    voice.countdownTickDuration = .milliseconds(20)
    voice.endpointCheckInterval = .milliseconds(15)
    voice.sendFlushTimeout = .milliseconds(20)
    voice.foreground(true)

    voice.setHandsFreeMode(true)
    try await wait { voice.phase == .listening }
    #expect(voice.readAloud)
    // Hands-free keeps deterministic low-latency HFP rather than high-latency HQ Bluetooth recording.
    #expect(audio.highQualityRequests.last == false)

    // Lock phone while hands-free is armed: session stays alive.
    voice.foreground(false, background: true)
    #expect(voice.phase == .listening && audio.active)

    // Speak turn → silence → countdown → auto-send → waiting for reply.
    audio.output?.yield(.words("Summarize the failing build logs", final: false))
    try await wait { detail.draft == "Summarize the failing build logs" }
    clock = clock.addingTimeInterval(2.5)
    try await wait { sentCount(client) == 1 }
    try await wait { voice.phase == .waitingForReply }

    // Reply arrives while locked → spoken keeping recording session → mic reopens automatically.
    let reply = TranscriptEntry(id: "r1", role: .assistant, text: "All tests passed.", timestamp: Date())
    detail.store.apply(.transcript(sessionId: detail.sessionId, entries: [reply], replace: false))
    voice.transcriptChanged()
    #expect(voice.phase == .speaking)
    #expect(audio.spoken.last == "All tests passed.")
    #expect(audio.keepRecordingSpeechFlags.last == true)
    audio.didSpeak?()
    try await wait { voice.phase == .listening }

    // Permission prompt arrives: hard gate pauses hands-free, speaks heads-up, never writes to PTY.
    var blocked = try #require(detail.session)
    blocked.pendingPermission = PermissionRequest(
      id: "perm-1", kind: .toolUse, tool: "Bash", summary: "Run git push", detail: "git push", askedAt: .now
    )
    detail.store.apply(.sessionUpdated(seq: 2, session: blocked))
    voice.handleSessionStateChanged()
    #expect(voice.handsFreePaused)
    #expect(voice.handsFreePermissionNotice != nil)
    #expect(audio.spoken.last == "Claude needs your approval on screen.")
    #expect(sentCount(client) == 1)

    // Finishing the heads-up does NOT reopen the mic while approval is pending.
    audio.didSpeak?()
    #expect(voice.phase == .ready)

    // Mute gesture cancels countdown cleanly and never sends.
    voice.leave()
    #expect(!voice.handsFreeMode)
  }

  @Test func muteGestureCancelsCountdownWithoutSending() {
    let (detail, client) = LiveTypingModelTests().make()
    let audio = HandsFreeTestVoiceAudio()
    let voice = VoiceModel(detail: detail, audio: audio, language: .english, readAloud: false)
    voice.countdownTickDuration = .seconds(5)
    voice.foreground(true)
    detail.draft = "Please refactor the authentication middleware"
    voice.startAutoSendCountdown()
    #expect(voice.phase == .countdown)
    voice.handleInputMuteChanged(true)
    #expect(voice.phase == .ready)
    #expect(sentCount(client) == 0)
  }

  private func sentCount(_ client: FakeHostClient) -> Int {
    client.calls.count { call in
      switch call {
      case .text, .submitLive: true
      default: false
      }
    }
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
  }
}
