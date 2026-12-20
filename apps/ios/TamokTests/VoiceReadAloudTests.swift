import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

final class TestNowPlaying: VoiceNowPlaying {
  var infos: [NowPlayingInfo] = []
  var commands: RemoteCommands?
  var cleared = 0

  func update(_ info: NowPlayingInfo, commands: RemoteCommands) {
    infos.append(info)
    self.commands = commands
  }

  func clear() {
    cleared += 1
    commands = nil
  }
}

/// Read Aloud as a player: never replays history after dictation, Play starts on the latest reply, Previous/Next,
/// speed, Now Playing and the chosen voice.
@Suite(.timeLimit(.minutes(5)))
struct VoiceReadAloudTests {
  let audio = TestVoiceAudio()
  let nowPlaying = TestNowPlaying()

  static let history: [TranscriptEntry] = [
    TranscriptEntry(id: "a1", role: .assistant, text: "First reply."),
    TranscriptEntry(id: "u1", role: .user, text: "Question"),
    TranscriptEntry(id: "a2", role: .assistant, text: "Second reply."),
    TranscriptEntry(id: "t1", role: .tool, text: "tool output"),
    TranscriptEntry(id: "a3", role: .assistant, text: "Third reply."),
  ]

  func model(readAloud: Bool = true, defaults: UserDefaults? = nil) -> VoiceModel {
    let detail = ComposerSnapshotTests.model(.empty)
    detail.store.apply(.transcript(sessionId: detail.sessionId, entries: Self.history, replace: true))
    let store = VoiceSelectionStore(defaults: defaults ?? Self.freshDefaults())
    let voice = VoiceModel(
      detail: detail, audio: audio, language: .english, readAloud: readAloud,
      nowPlaying: nowPlaying, voiceStore: store
    )
    voice.foreground(true)
    return voice
  }

  static func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "tamok.test.voice." + UUID().uuidString) ?? .standard
  }

  func apply(_ voice: VoiceModel, _ entries: [TranscriptEntry], replace: Bool = false) {
    voice.detail.store.apply(.transcript(sessionId: voice.detail.sessionId, entries: entries, replace: replace))
    voice.transcriptChanged()
  }

  @Test func stoppingDictationNeverReadsAnOlderReply() async throws {
    let voice = model()
    voice.talk()
    try await wait { voice.phase == .listening }
    // While dictating: the transcript reloads through empty, an old reply reappears under a new ID, and a new
    // reply lands. None of them may be read when dictation stops.
    apply(voice, [], replace: true)
    apply(voice, Self.history, replace: true)
    apply(voice, [TranscriptEntry(id: "a3-copy", role: .assistant, text: "Third reply.")])
    apply(voice, [TranscriptEntry(id: "a4", role: .assistant, text: "Arrived while dictating.")])
    voice.talk()
    audio.output?.yield(.words("Done.", final: true))
    try await wait { voice.phase == .ready }
    #expect(audio.spoken.isEmpty)
    // After dictation, a reload of history (old timestamps, new IDs) stays silent; a genuinely new reply is read.
    let old = Date().addingTimeInterval(-3600)
    apply(voice, [TranscriptEntry(id: "old", role: .assistant, text: "Yesterday", timestamp: old)])
    #expect(audio.spoken.isEmpty)
    apply(voice, [TranscriptEntry(id: "a5", role: .assistant, text: "Brand new.", timestamp: Date())])
    #expect(audio.spoken == ["Brand new."])
  }

  @Test func autoReadSpeaksOnlyRepliesAfterItWasTurnedOn() {
    let voice = model(readAloud: false)
    apply(voice, [TranscriptEntry(id: "a4", role: .assistant, text: "Before enabling.")])
    voice.setReadAloud(true)
    #expect(audio.spoken.isEmpty, "turning auto-read on never reads what is already on screen")
    apply(voice, [TranscriptEntry(id: "a5", role: .assistant, text: "After enabling.")])
    #expect(audio.spoken == ["After enabling."])
  }

  @Test func multiFrameReplaceRefreshNeverLoopsTheLastSpokenReply() {
    let voice = model(readAloud: true)
    let reply = TranscriptEntry(id: "step-198", role: .assistant, text: "Cross-stack fix ready.", timestamp: Date())
    apply(voice, [reply])
    #expect(audio.spoken == ["Cross-stack fix ready."])
    #expect(voice.phase == .speaking)
    // Host splits a large replace=true transcript across two frames: frame 1 has only the older prefix,
    // and frame 2 appends the tail (including step-198) back. Neither frame may re-queue step-198.
    apply(voice, Array(Self.history.prefix(2)), replace: true)
    apply(voice, Array(Self.history.dropFirst(2)) + [reply], replace: false)
    // Even if the entry's ID shifts (e.g. step-198 -> step-197) or the app returns from another app mid-playback,
    // the already-spoken reply must finish cleanly without looping.
    voice.foreground(false)
    voice.foreground(true)
    apply(voice, Array(Self.history.prefix(2)), replace: true)
    apply(
      voice,
      Array(Self.history.dropFirst(2))
        + [TranscriptEntry(id: "step-197", role: .assistant, text: "Cross-stack fix ready.", timestamp: Date())],
      replace: false
    )
    audio.didSpeak?()
    #expect(voice.phase == .ready)
    #expect(audio.spoken == ["Cross-stack fix ready."], "finished playback must not loop")
  }

  @Test func manualPlayStartsOnTheLatestReply() {
    let voice = model(readAloud: false)
    voice.playLatest()
    #expect(audio.spoken == ["Third reply."])
    #expect(voice.speakingEntryId == "a3")
    #expect(voice.playbackPosition?.index == 3 && voice.playbackPosition?.count == 3)
    #expect(voice.speakingSnippet == "Third reply.")
  }

  @Test func previousAndNextStepThroughAssistantRepliesOnly() {
    let voice = model(readAloud: false)
    voice.playLatest()
    voice.playPrevious()
    #expect(voice.speakingEntryId == "a2")
    voice.playPrevious()
    #expect(voice.speakingEntryId == "a1")
    voice.playPrevious()
    #expect(voice.speakingEntryId == "a1", "Previous on the first reply starts it again")
    voice.playNext()
    voice.playNext()
    #expect(voice.speakingEntryId == "a3")
    let count = audio.spoken.count
    voice.playNext()
    #expect(audio.spoken.count == count && voice.speakingEntryId == "a3", "Next on the last reply does nothing")
    #expect(audio.spoken == [
      "Third reply.",
      "Second reply.",
      "First reply.",
      "First reply.",
      "Second reply.",
      "Third reply.",
    ])
    #expect(audio.stoppedSpeaking >= 5, "stepping keeps the audio session active")
    #expect(nowPlaying.cleared == 0)
  }

  @Test func speedCyclesAndAppliesToTheNextReply() {
    let voice = model(readAloud: false)
    #expect(voice.speechRate == .normal)
    voice.cycleSpeechRate()
    #expect(voice.speechRate == .brisk && voice.speechRate.label == "1.25×")
    voice.cycleSpeechRate()
    #expect(voice.speechRate == .fast && voice.speechRate.label == "1.5×")
    voice.playLatest()
    #expect(audio.spokenRates.last == .fast)
    #expect(nowPlaying.infos.last?.rate == 1.5)
    voice.cycleSpeechRate()
    #expect(voice.speechRate == .normal && nowPlaying.infos.last?.rate == 1.0)
  }

  @Test func nowPlayingShowsTheSessionAndRemoteControlsDriveThePlayer() throws {
    let voice = model(readAloud: false)
    voice.playLatest()
    let info = try #require(nowPlaying.infos.last)
    #expect(info.title == "Refactor the config parser")
    #expect(info.artist == "Tamok · Claude")
    #expect(info.position == "Reply 3 of 3")
    #expect(info.rate == 1.0)
    let commands = try #require(nowPlaying.commands)
    commands.togglePlayPause()
    #expect(voice.phase == .paused && nowPlaying.infos.last?.rate == 0)
    commands.play()
    #expect(voice.phase == .speaking)
    commands.previous()
    #expect(voice.speakingEntryId == "a2" && nowPlaying.infos.last?.position == "Reply 2 of 3")
    commands.next()
    #expect(voice.speakingEntryId == "a3")
    commands.pause()
    #expect(voice.phase == .paused)
    voice.interrupt()
    #expect(nowPlaying.cleared == 1 && nowPlaying.commands == nil)
  }

  @Test func readingContinuesOnTheLockScreenAndFinishesCleanly() throws {
    let voice = model(readAloud: false)
    voice.playLatest()
    voice.foreground(false)
    voice.foreground(false, background: true)
    #expect(voice.phase == .speaking && audio.active)
    try #require(nowPlaying.commands).previous()
    #expect(voice.speakingEntryId == "a2", "AirPods Previous works while locked")
    audio.didSpeak?()
    #expect(voice.phase == .ready && nowPlaying.cleared == 1, "the reply ends; Tamok leaves Now Playing")
    #expect(audio.spoken.count == 2, "a finished reply never runs on into the next one")
  }

  @Test func chosenVoicePersistsAppliesAndFallsBackWhenUninstalled() {
    let defaults = Self.freshDefaults()
    let ava = VoiceOption(id: "com.apple.voice.premium.en-US.Ava", name: "Ava", language: "en-US", quality: .premium)
    audio.installed = [ava]
    let voice = model(readAloud: false, defaults: defaults)
    voice.chooseVoice(ava.id, for: .english)
    #expect(VoiceSelectionStore(defaults: defaults).identifier(for: .english) == ava.id)
    #expect(voice.chosenVoices[.english] == ava.id)
    voice.playLatest()
    #expect(audio.voiceIdentifiers.last == ava.id)

    let reopened = VoiceModel(
      detail: voice.detail, audio: audio, language: .english, readAloud: false,
      voiceStore: VoiceSelectionStore(defaults: defaults)
    )
    #expect(reopened.chosenVoices[.english] == ava.id)

    audio.installed = []
    voice.playPrevious()
    #expect(audio.voiceIdentifiers.last == .some(nil), "an uninstalled voice falls back to Automatic")
    voice.chooseVoice(nil, for: .english)
    #expect(VoiceSelectionStore(defaults: defaults).identifier(for: .english) == nil)
  }

  @Test func previewPlaysASampleWithThatVoice() {
    let voice = model(readAloud: false)
    voice.previewVoice("com.apple.voice.enhanced.nb-NO.Nora", for: .norwegian)
    #expect(voice.phase == .speaking && voice.speakingEntryId == nil)
    #expect(audio.spokenLanguages.last == .norwegian)
    #expect(audio.voiceIdentifiers.last == "com.apple.voice.enhanced.nb-NO.Nora")
  }

  @Test func catalogListsTheReadingLanguageFirstAndBestQualityFirst() {
    let voices = [
      VoiceOption(id: "1", name: "Samantha", language: "en-US", quality: .standard),
      VoiceOption(id: "2", name: "Zoe", language: "en-US", quality: .premium),
      VoiceOption(id: "3", name: "Evan", language: "en-US", quality: .enhanced),
      VoiceOption(id: "4", name: "Daniel", language: "en-GB", quality: .enhanced),
      VoiceOption(id: "5", name: "Nora", language: "nb-NO", quality: .standard),
    ]
    let english = VoiceCatalog.sections(for: .english, voices: voices)
    #expect(english.map(\.title) == ["English", "Other English voices", "Other languages"])
    #expect(english[0].options.map(\.name) == ["Zoe", "Evan", "Samantha"])
    #expect(english[1].options.map(\.name) == ["Daniel"])
    let norwegian = VoiceCatalog.sections(for: .norwegian, voices: voices)
    #expect(norwegian.first?.options.map(\.name) == ["Nora"])
    let store = VoiceSelectionStore(defaults: Self.freshDefaults())
    store.set("2", for: .english)
    #expect(store.resolved(for: .english, installed: voices) == "2")
    #expect(store.resolved(for: .english, installed: []) == nil)
    #expect(store.resolved(for: .norwegian, installed: voices) == nil)
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
  }
}
