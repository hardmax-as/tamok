import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Dictation keeps every utterance across pauses, and streams live to the Mac terminal without pressing Enter.
@Suite(.timeLimit(.minutes(5)))
struct VoiceDictationTests {
  @Test func pausesCommitEarlierUtterancesInsteadOfWipingThem() {
    var transcript = DictationTranscript(prefix: "Existing draft.")
    transcript.update("Fix the", final: false)
    transcript.update("Fix the parser.", final: false)
    // ~2 s pause: the recognizer restarts with only the new utterance.
    transcript.update("Then", final: false)
    transcript.update("Then run the tests.", final: false)
    transcript.update("Ship", final: false)
    transcript.update("Ship it", final: false)
    #expect(transcript.text == "Existing draft. Fix the parser. Then run the tests. Ship it")
    transcript.update("Ship it now.", final: true)
    #expect(transcript.text == "Existing draft. Fix the parser. Then run the tests. Ship it now.")
    transcript.update("And merge.", final: false)
    #expect(transcript.text == "Existing draft. Fix the parser. Then run the tests. Ship it now. And merge.")
  }

  @Test func revisionsOfOneUtteranceReplaceInsteadOfDuplicating() {
    var transcript = DictationTranscript(prefix: "")
    transcript.update("I want", final: false)
    transcript.update("I went to", final: false)
    transcript.update("I went to the store", final: false)
    transcript.update("I went to the store,", final: false)
    #expect(transcript.text == "I went to the store,")
    #expect(transcript.committed.isEmpty)
  }

  @Test func aFinishedSentenceFollowedByADifferentOneIsANewUtterance() {
    var transcript = DictationTranscript(prefix: "Note: ")
    transcript.update("Hi.", final: false)
    transcript.update("Fix the tests", final: false)
    #expect(transcript.text == "Note: Hi. Fix the tests")
    #expect(!DictationTranscript.startsNewUtterance(previous: "Hi.", next: "Hi. Fix"))
    #expect(!DictationTranscript.startsNewUtterance(previous: "Run the build", next: "Run the builds"))
    #expect(DictationTranscript.startsNewUtterance(previous: "Run the whole build again", next: "Then"))
  }

  @Test func emptyResultsNeverEraseText() {
    var transcript = DictationTranscript(prefix: "Draft")
    let grew = transcript.update("Words", final: false)
    let erased = transcript.update("", final: false)
    #expect(grew && !erased)
    #expect(transcript.text == "Draft Words")
  }

  @Test func dictationAcrossPausesKeepsTheDraftInTheModel() async throws {
    let audio = TestVoiceAudio()
    let voice = VoiceModel(
      detail: ComposerSnapshotTests.model(.empty), audio: audio, language: .english, readAloud: false
    )
    voice.detail.draft = "Existing draft."
    voice.foreground(true)
    voice.talk()
    try await wait { voice.phase == .listening }
    let output = try #require(audio.output)
    output.yield(.words("Refactor the parser.", final: false))
    try await wait { voice.detail.draft == "Existing draft. Refactor the parser." }
    output.yield(.words("Then", final: false))
    output.yield(.words("Then add tests", final: false))
    try await wait { voice.detail.draft == "Existing draft. Refactor the parser. Then add tests" }
    voice.talk()
    audio.output?.yield(.words("Then add tests.", final: true))
    try await wait { voice.phase == .ready }
    #expect(voice.detail.draft == "Existing draft. Refactor the parser. Then add tests.")
  }

  @Test func inlineDictationMirrorsLiveWithoutFocusAndNeverSubmits() async throws {
    let (detail, client) = LiveTypingModelTests().make()
    detail.composerFocused = false
    #expect(!detail.canMirror)
    let audio = TestVoiceAudio()
    let voice = VoiceModel(detail: detail, audio: audio, language: .english, readAloud: false)
    voice.foreground(true)
    voice.talk()
    try await wait { voice.phase == .listening }
    #expect(detail.voiceDictating && detail.canMirror)
    let output = try #require(audio.output)
    output.yield(.words("Run the", final: false))
    try await wait { detail.draft == "Run the" }
    await detail.settleLiveTyping()
    output.yield(.words("Run the tests", final: false))
    try await wait { detail.draft == "Run the tests" }
    await detail.settleLiveTyping()
    #expect(LiveTypingModelTests().edits(client).map(\.text) == ["Run the", "Run the tests"])

    voice.talk()
    audio.output?.yield(.words("Run the tests.", final: true))
    try await wait { voice.phase == .ready }
    await detail.settleLiveTyping()
    #expect(!detail.voiceDictating && !detail.canMirror)
    let afterStop = client.calls.count
    detail.editDraft("Run the tests. Edited")
    await detail.settleLiveTyping()
    #expect(client.calls.count == afterStop, "nothing mirrors once dictation ended and the field is unfocused")
    #expect(!client.calls.contains { call in
      switch call {
      case .text, .submitLive: true
      default: false
      }
    }, "dictation never presses Enter or sends")
  }

  @Test func cancelAndCloseEndLiveDictation() async throws {
    let (detail, client) = LiveTypingModelTests().make()
    detail.composerFocused = false
    let audio = TestVoiceAudio()
    let voice = VoiceModel(detail: detail, audio: audio, language: .english, readAloud: false)
    voice.foreground(true)
    voice.startDictation()
    try await wait { detail.voiceDictating }
    voice.cancelDictation()
    #expect(!detail.voiceDictating && voice.phase == .ready)

    voice.startDictation()
    try await wait { detail.voiceDictating }
    detail.closeComposer()
    #expect(!detail.voiceDictating)
    detail.editDraft("after close")
    await detail.settleLiveTyping()
    #expect(LiveTypingModelTests().edits(client).isEmpty)
  }

  @Test func fastRecognizerUpdatesCoalesceIntoFewEdits() async {
    let (detail, client) = LiveTypingModelTests().make()
    detail.composerFocused = false
    detail.beginVoiceDictation()
    for text in ["a", "a quick", "a quick brown", "a quick brown fox", "a quick brown fox jumps"] {
      detail.dictateDraft(text)
    }
    await detail.settleLiveTyping()
    let sent = LiveTypingModelTests().edits(client).map(\.text)
    #expect(sent.last == "a quick brown fox jumps")
    #expect(sent.count < 5, "the edit loop sends the latest whole draft, not every partial")
    detail.endVoiceDictation()
  }

  @Test func inputFormatGuardRejectsMissingOrZeroRateRoutesBeforeInstallTap() {
    #expect(
      DeviceVoiceAudio.hasValidInputFormat(
        inputAvailable: true, inputSampleRate: 48000, inputChannelCount: 1,
        outputSampleRate: 48000, outputChannelCount: 1
      )
    )
    #expect(
      !DeviceVoiceAudio.hasValidInputFormat(
        inputAvailable: false, inputSampleRate: 48000, inputChannelCount: 1,
        outputSampleRate: 48000, outputChannelCount: 1
      )
    )
    #expect(
      !DeviceVoiceAudio.hasValidInputFormat(
        inputAvailable: true, inputSampleRate: 0, inputChannelCount: 1,
        outputSampleRate: 48000, outputChannelCount: 1
      )
    )
    #expect(
      !DeviceVoiceAudio.hasValidInputFormat(
        inputAvailable: true, inputSampleRate: 48000, inputChannelCount: 0,
        outputSampleRate: 48000, outputChannelCount: 1
      )
    )
    #expect(
      !DeviceVoiceAudio.hasValidInputFormat(
        inputAvailable: true, inputSampleRate: 48000, inputChannelCount: 1,
        outputSampleRate: 0, outputChannelCount: 1
      )
    )
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
  }
}
