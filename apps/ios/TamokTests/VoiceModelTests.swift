import Foundation
import Observation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

final class TestVoiceAudio: VoiceAudio {
  var available = true
  var permission: (() async -> Void)?
  var active = false
  var endRequested = false
  var paused = false
  var spoken: [String] = []
  var spokenLanguages: [VoiceLanguage] = []
  var spokenRates: [VoiceSpeechRate] = []
  var voiceIdentifiers: [String?] = []
  var installed: [VoiceOption] = []
  var stoppedSpeaking = 0
  var lastContextualStrings: [String] = []
  var output: AsyncStream<VoiceRecognitionEvent>.Continuation?
  var didSpeak: (() -> Void)?

  func authorize(_: VoiceLanguage) async throws {
    await permission?()
    guard available else { throw VoiceError(message: "On-device recognition is unavailable.") }
  }

  func listen(_: VoiceLanguage) throws -> AsyncStream<VoiceRecognitionEvent> {
    try listen(.english, contextualStrings: [])
  }

  func listen(_: VoiceLanguage, contextualStrings: [String]) throws -> AsyncStream<VoiceRecognitionEvent> {
    active = true
    lastContextualStrings = contextualStrings
    let pair = AsyncStream<VoiceRecognitionEvent>.makeStream()
    output = pair.continuation
    return pair.stream
  }

  func finishListening() {
    endRequested = true
  }

  func speak(_ text: String, language: VoiceLanguage, finished: @escaping () -> Void) throws {
    try speak(text, language: language, rate: .normal, finished: finished)
  }

  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate: VoiceSpeechRate,
    finished: @escaping () -> Void
  ) throws {
    active = true
    paused = false
    spoken.append(text)
    spokenLanguages.append(language)
    spokenRates.append(rate)
    didSpeak = finished
  }

  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate: VoiceSpeechRate,
    voiceIdentifier: String?,
    finished: @escaping () -> Void
  ) throws {
    voiceIdentifiers.append(voiceIdentifier)
    try speak(text, language: language, rate: rate, finished: finished)
  }

  func stopSpeaking() {
    stoppedSpeaking += 1
    paused = false
    didSpeak = nil
  }

  func installedVoices() -> [VoiceOption] {
    installed
  }

  func pauseSpeaking() {
    paused = true
  }

  func resumeSpeaking() {
    paused = false
  }

  func stop() {
    active = false
    paused = false
    output?.finish()
    output = nil
    didSpeak = nil
  }
}

@Suite(.timeLimit(.minutes(5)))
struct VoiceModelTests {
  let audio = TestVoiceAudio()

  func model() -> VoiceModel {
    let detail = ComposerSnapshotTests.model(.live)
    detail.draft = "Existing draft."
    detail.store.apply(.transcript(sessionId: detail.sessionId, entries: [], replace: true))
    let model = VoiceModel(detail: detail, audio: audio, language: .english, readAloud: true)
    model.foreground(true)
    return model
  }

  @Test(.timeLimit(.minutes(1))) func partialsReplaceOnlyDictationAndLeaveDeactivatesAudio() async throws {
    let voice = model()
    voice.talk()
    try await wait { voice.phase == .listening }
    // Observe the draft before delivering the partial. With parallel snapshots, the consumer can be
    // delayed beyond the poll's wall-clock deadline even though the event is buffered.
    let (changes, changed) = AsyncStream<Void>.makeStream()
    withObservationTracking {
      _ = voice.detail.draft
    } onChange: {
      changed.yield(())
      changed.finish()
    }
    let output = try #require(audio.output)
    output.yield(.words("First", final: false))
    var updates = changes.makeAsyncIterator()
    let update = await updates.next()
    try #require(update != nil)
    try #require(voice.detail.draft == "Existing draft. First")
    voice.talk()
    #expect(audio.endRequested)
    audio.output?.yield(.words("First sentence.", final: true))
    try await wait { voice.phase == .ready }
    #expect(voice.detail.draft == "Existing draft. First sentence.")
    #expect(voice.detail.outbox.isEmpty)
    #expect(!audio.active)
    voice.talk()
    try await wait { voice.phase == .listening }
    let late = audio.output
    voice.leave()
    late?.yield(.words("late", final: true))
    #expect(!audio.active)
    #expect(voice.detail.draft == "Existing draft. First sentence.")
  }

  @Test func refusesUnavailableRecognitionBeforeCapture() async throws {
    let voice = model()
    audio.available = false
    voice.talk()
    try await wait { voice.message != nil }
    #expect(voice.message == "On-device recognition is unavailable.")
    #expect(!audio.active && voice.phase == .ready && voice.detail.draft == "Existing draft.")
  }

  @Test func readsNewAssistantTextSkipsFencesAndInterruptsForTalk() async throws {
    let voice = model()
    func append(_ id: String, _ role: TranscriptEntry.Role, _ text: String) {
      let entry = TranscriptEntry(id: id, role: role, text: text)
      voice.detail.store.apply(.transcript(sessionId: voice.detail.sessionId, entries: [entry], replace: false))
      voice.transcriptChanged()
    }
    append("1", .tool, "private tool output")
    append("2", .user, "my question")
    append("3", .assistant, "Answer\n````swift\ncode\n```\nmore code\n````\nDone.")
    #expect(audio.spoken == ["Answer\nCode block skipped.\nDone."])
    let late = audio.didSpeak
    voice.talk()
    try await wait { voice.phase == .listening }
    late?()
    #expect(voice.phase == .listening)
    voice.foreground(false, background: true)
    append("4", .assistant, "while locked")
    voice.foreground(true)
    voice.setReadAloud(false)
    append("5", .assistant, "while muted")
    voice.setReadAloud(true)
    append("6", .assistant, "Next\n~~~sh\nsecret")
    #expect(audio.spoken.last == "Next\nCode block skipped.")
    voice.interrupt()
    #expect(!audio.active && voice.phase == .ready)
    #expect(audio.spoken.count == 2)
  }

  @Test func permissionReturningAfterLockCannotRestartTheMicrophone() async throws {
    let voice = model()
    var permissionReply: CheckedContinuation<Void, Never>?
    audio.permission = {
      await withCheckedContinuation { permissionReply = $0 }
    }
    voice.talk()
    try await wait { permissionReply != nil }
    voice.foreground(false, background: true)
    permissionReply?.resume()
    voice.foreground(true)
    await Task.yield()
    #expect(voice.phase == .ready && !audio.active)
    #expect(voice.detail.draft == "Existing draft.")
  }

  @Test func unrelatedSessionAndQuotedCodeStaySilent() {
    let voice = model()
    let entry = TranscriptEntry(id: "new", role: .assistant, text: "> ```sh\n> hidden\n> ```")
    voice.detail.store.apply(.transcript(sessionId: "another", entries: [entry], replace: false))
    voice.transcriptChanged()
    #expect(audio.spoken.isEmpty)
    voice.detail.store.apply(.transcript(sessionId: voice.detail.sessionId, entries: [entry], replace: false))
    voice.transcriptChanged()
    #expect(audio.spoken == ["Code block skipped."])
  }

  @Test func firstTranscriptIsSilentAndRevisionsReadOnlyNewWords() {
    var replies = SpokenReplies()
    let old = TranscriptEntry(id: "1", role: .assistant, text: "Already visible")
    _ = replies.update(nil, language: .english)
    #expect(replies.update([old], language: .english).isEmpty)
    var revised = old
    revised.text += " some more."
    #expect(replies.update([revised], language: .english) == ["some more."])
    #expect(replies.update([revised], language: .english).isEmpty)
  }

  @Test func cancelDictationRestoresPreDictationDraftAndLevelsUpdateWaveform() async throws {
    let voice = model()
    voice.startDictation()
    try await wait { voice.phase == .listening }
    #expect(audio.lastContextualStrings.contains("Tamok"))
    audio.output?.yield(.level(0.85))
    audio.output?.yield(.words("Discard me", final: false))
    try await wait { voice.detail.draft == "Existing draft. Discard me" }
    #expect(voice.levels.last == 0.85)
    voice.cancelDictation()
    #expect(voice.phase == .ready)
    #expect(voice.detail.draft == "Existing draft.")
    #expect(!audio.active)
  }

  @Test func audioInterruptionPreservesDictatedWordsAndHeadphoneDisconnectPausesSpeech() async throws {
    let voice = model()
    voice.startDictation()
    try await wait { voice.phase == .listening }
    audio.output?.yield(.words("Keep through call", final: false))
    try await wait { voice.detail.draft == "Existing draft. Keep through call" }
    voice.handleAudioInterruption()
    #expect(voice.phase == .ready)
    #expect(voice.detail.draft == "Existing draft. Keep through call")

    voice.setReadAloud(false)
    voice.cycleSpeechRate()
    voice.speakMessage(entryId: "m1", text: "**Bela Flor:** skal jeg sende spørsmålene nå?")
    #expect(voice.phase == .speaking)
    #expect(voice.speakingEntryId == "m1")
    #expect(audio.spokenLanguages.last == .norwegian)
    #expect(audio.spokenRates.last == .brisk)
    voice.handleHeadphonesDisconnected()
    #expect(voice.phase == .paused && audio.paused)
    voice.togglePauseSpeaking()
    #expect(voice.phase == .speaking && !audio.paused)
    voice.speakMessage(entryId: "m1", text: "toggle off")
    #expect(voice.phase == .ready && voice.speakingEntryId == nil)
  }

  @Test func spokenTextCleansMarkdownURLsPathsAndDetectsLanguage() {
    let cleaned = SpokenReplies.spokenText(
      for: "Check **deploy** at https://github.com/hardmax-as/tamok/pull/492 and /Users/example/src/App.swift.",
      language: .english
    )
    #expect(cleaned.contains("deploy"))
    #expect(!cleaned.contains("**"))
    #expect(cleaned.contains("github.com"))
    #expect(!cleaned.contains("/pull/492"))
    #expect(cleaned.contains("App.swift"))
    #expect(!cleaned.contains("/Users/example"))
    #expect(SpokenReplies.preferredLanguage(for: "Ja, jeg er her. Økta er klar.", fallback: .english) == .norwegian)
    #expect(SpokenReplies.preferredLanguage(for: "The tests are passing and ready.", fallback: .norwegian) == .english)
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
  }
}
