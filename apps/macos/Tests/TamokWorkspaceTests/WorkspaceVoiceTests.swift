import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

private final class FakeWorkspaceVoiceAudio: WorkspaceVoiceAudioClient {
  var onInputMuted: ((Bool) -> Void)?
  var preferBuiltInCalls: [Bool] = []
  var spoken: [String] = []
  var cues: [WorkspaceVoiceCue] = []
  var stoppedCount = 0
  var output: AsyncStream<WorkspaceVoiceRecognitionEvent>.Continuation?
  var didSpeak: (() -> Void)?

  func authorize(_: WorkspaceVoiceLanguage) async throws {}

  func listen(
    _: WorkspaceVoiceLanguage,
    contextualStrings _: [String],
    preferBuiltInMic: Bool
  ) throws -> AsyncStream<WorkspaceVoiceRecognitionEvent> {
    preferBuiltInCalls.append(preferBuiltInMic)
    let pair = AsyncStream<WorkspaceVoiceRecognitionEvent>.makeStream()
    output = pair.continuation
    return pair.stream
  }

  func finishListening() {}

  func speak(
    _ text: String,
    language _: WorkspaceVoiceLanguage,
    rate _: WorkspaceVoiceSpeechRate,
    finished: @escaping () -> Void
  ) throws {
    spoken.append(text)
    didSpeak = finished
  }

  func stopSpeaking() {
    didSpeak = nil
  }

  func playCue(_ cue: WorkspaceVoiceCue) {
    cues.append(cue)
  }

  func stopAll() {
    stoppedCount += 1
    output?.finish()
    output = nil
    didSpeak = nil
  }
}

@Suite(.timeLimit(.minutes(5)))
struct WorkspaceVoicePolicyTests {
  @Test func settingsDefaultCompletelyOffWithAirPodsMicProtectionOn() {
    let suite = "tamok.test.mac.voice." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    let settings = WorkspaceVoiceSettings(defaults: defaults, locale: Locale(identifier: "en_US"))
    #expect(!settings.enabled)
    #expect(settings.shortcut == .none)
    #expect(settings.preferBuiltInMic)
    #expect(!settings.autoSend)
    #expect(!settings.readAloud)
    #expect(settings.countdownSeconds == 3)
    #expect(settings.silenceSeconds == 1.8)

    settings.enabled = true
    settings.shortcut = .rightOptionHold
    settings.autoSend = true
    settings.readAloud = true
    let reloaded = WorkspaceVoiceSettings(defaults: defaults, locale: Locale(identifier: "en_US"))
    #expect(reloaded.enabled && reloaded.shortcut == .rightOptionHold && reloaded.autoSend && reloaded.readAloud)
  }

  @Test func sendGuardBlocksPermissionsPlainShellsWorkingShortRiskyAndCancel() {
    let idleAgent = WorkspaceVoiceSendGuard.TargetContext(
      hasActiveTerminal: true, isPlainShell: false, pendingPermission: false, state: .idle
    )
    #expect(WorkspaceVoiceSendGuard.evaluate(text: "Run all unit tests", target: idleAgent) == .autoSend)

    var blocked = idleAgent
    blocked.pendingPermission = true
    #expect(isHeld(WorkspaceVoiceSendGuard.evaluate(text: "Yes please allow that", target: blocked)))

    var shell = idleAgent
    shell.isPlainShell = true
    #expect(isHeld(WorkspaceVoiceSendGuard.evaluate(text: "List every directory here", target: shell)))

    var working = idleAgent
    working.state = .working
    #expect(isHeld(WorkspaceVoiceSendGuard.evaluate(text: "Check the logs next", target: working)))

    #expect(isHeld(WorkspaceVoiceSendGuard.evaluate(text: "Run tests", target: idleAgent)))
    #expect(isHeld(WorkspaceVoiceSendGuard.evaluate(text: "Please run rm -rf build", target: idleAgent)))
    #expect(isHeld(WorkspaceVoiceSendGuard.evaluate(text: "Refactor the router avbryt", target: idleAgent)))
  }

  @Test func sanitizedTranscriptStripsBracketedPasteEscapesAndControlBytes() {
    let hostile = "hello\u{1B}[201~\r\nrm -rf /\u{00} world"
    let clean = WorkspaceVoiceSendGuard.sanitizedTranscript(hostile)
    #expect(!clean.contains("\u{1B}"))
    #expect(!clean.contains("\r"))
    #expect(!clean.contains("\n"))
    #expect(!clean.contains("\u{00}"))
    #expect(!clean.contains("[201~"))
    #expect(clean.contains("hello"))
    #expect(clean.contains("world"))
  }

  @Test func endpointDetectorAdaptsToNoiseAndExtendsConnectors() {
    let start = Date(timeIntervalSince1970: 5000)
    var detector = WorkspaceVoiceEndpointDetector(startedAt: start)
    for i in 0 ..< 12 {
      detector.recordLevel(0.34, at: start.addingTimeInterval(Double(i) * 0.05))
    }
    #expect(detector.effectiveSpeechThreshold >= 0.45)
    detector.recordWords("Check the parser og", at: start.addingTimeInterval(1))
    #expect(
      detector.evaluate(currentText: "Check the parser og", silenceThreshold: 1.8, at: start.addingTimeInterval(3.0))
        == .keepListening
    )
    #expect(
      detector.evaluate(currentText: "Check the parser og", silenceThreshold: 1.8, at: start.addingTimeInterval(3.7))
        == .endpoint
    )
  }

  private func isHeld(_ decision: WorkspaceVoiceSendGuard.Decision) -> Bool {
    if case .holdForReview = decision {
      true
    } else {
      false
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct WorkspaceVoiceControllerTests {
  @Test func disabledSettingsNeverStartsAudioOrDictation() {
    let suite = "tamok.test.mac.voice.ctrl." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    let settings = WorkspaceVoiceSettings(defaults: defaults)
    let audio = FakeWorkspaceVoiceAudio()
    let controller = WorkspaceVoiceController(settings: settings, audio: audio)
    controller.toggleDictation()
    #expect(controller.phase == .idle)
    #expect(audio.preferBuiltInCalls.isEmpty)
  }

  @Test func countdownCancelsCleanlyAndInsertsWithoutReturn() async throws {
    let suite = "tamok.test.mac.voice.countdown." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    let settings = WorkspaceVoiceSettings(defaults: defaults)
    settings.enabled = true
    settings.autoSend = true
    settings.countdownSeconds = 2

    let audio = FakeWorkspaceVoiceAudio()
    let workspace = Workspace(fixtures: Workspace.fixtures, defaults: defaults)
    let key = HostSessionKey(hostId: "ridge", sessionId: "s1")
    let controller = WorkspaceVoiceController(settings: settings, workspace: workspace, audio: audio)
    controller.countdownTickDuration = .seconds(5)

    struct CapturedWrite {
      let key: HostSessionKey
      let text: String
      let submit: Bool
    }
    var writes: [CapturedWrite] = []
    controller.writeToTerminal = { target, text, submit in
      writes.append(CapturedWrite(key: target, text: text, submit: submit))
      return true
    }

    controller.targetTabKey = key
    controller.draft = "Summarize the current pull request"
    controller.startCountdown()
    #expect(controller.phase == .countdown)

    // Cancelling during countdown inserts text without pressing Return.
    controller.cancelCountdown()
    #expect(controller.phase == .idle)
    try await wait { writes.count == 1 }
    #expect(writes[0].text == "Summarize the current pull request")
    #expect(writes[0].submit == false)
  }

  @Test func muteGestureCancelsActiveCountdownWithoutSubmitting() async throws {
    let suite = "tamok.test.mac.voice.mute." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    let settings = WorkspaceVoiceSettings(defaults: defaults)
    settings.enabled = true
    let audio = FakeWorkspaceVoiceAudio()
    let controller = WorkspaceVoiceController(settings: settings, audio: audio)
    controller.countdownTickDuration = .seconds(5)

    var submitted = false
    controller.writeToTerminal = { _, _, submit in
      if submit {
        submitted = true
      }
      return true
    }
    controller.targetTabKey = HostSessionKey(hostId: "ridge", sessionId: "s1")
    controller.draft = "Fix the broken test suite"
    controller.startCountdown()
    #expect(controller.phase == .countdown)
    controller.handleInputMuteChanged(true)
    #expect(controller.phase == .idle)
    try await Task.sleep(for: .milliseconds(30))
    #expect(!submitted)
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition())
  }
}
