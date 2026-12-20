import Foundation
import TamokClient
import TamokProtocol

/// Read Aloud as a player: Play starts on the latest reply, Previous and Next step through the assistant replies,
/// and the Lock Screen, Control Center and AirPods control the same player.
extension VoiceModel {
  /// The assistant replies Read Aloud can step through, oldest first.
  var playableReplies: [TranscriptEntry] {
    (detail.store.transcripts[detail.sessionId] ?? []).filter(SpokenReplies.isSpeakable)
  }

  /// The reply being read, as a 1-based position: "3 of 5".
  var playbackPosition: (index: Int, count: Int)? {
    guard let speakingEntryId else { return nil }
    let replies = playableReplies
    guard let index = replies.firstIndex(where: { $0.id == speakingEntryId }) else { return nil }
    return (index + 1, replies.count)
  }

  var positionLabel: String? {
    playbackPosition.map { "Reply \($0.index) of \($0.count)" }
  }

  /// Manual Play: always the latest assistant reply.
  func playLatest() {
    guard let latest = playableReplies.last else { return }
    play(entryId: latest.id, text: latest.text)
  }

  func playPrevious() {
    step(-1)
  }

  func playNext() {
    step(1)
  }

  /// Steps from the reply being read (or read last). Previous on the first reply starts it again; Next on the last
  /// does nothing.
  private func step(_ delta: Int) {
    let replies = playableReplies
    guard !replies.isEmpty else { return }
    let anchor = speakingEntryId ?? lastPlayedEntryId
    let current = anchor.flatMap { id in replies.firstIndex { $0.id == id } }
    let target = min(max((current ?? replies.count) + delta, 0), replies.count - 1)
    if target == current, delta > 0 {
      return
    }
    play(entryId: replies[target].id, text: replies[target].text)
  }

  /// Reads one message, replacing whatever is being read.
  func play(entryId: String?, text: String) {
    guard canPlay else { return }
    replies.markHeard(entryId: entryId, text: text)
    let detected = SpokenReplies.preferredLanguage(for: text, fallback: language)
    let cleaned = SpokenReplies.spokenText(for: text, language: detected)
    guard !cleaned.isEmpty else { return }
    if isReadingAloud {
      queue.removeAll()
      message = nil
      stopAudio(keepSession: true)
    } else {
      interrupt()
    }
    queue.append(QueuedSpeech(text: cleaned, language: detected, entryId: entryId, voice: voice(for: detected)))
    speakNext()
  }

  func speakNext() {
    guard phase == .ready || phase == .waitingForReply, canPlay, !queue.isEmpty else { return }
    let item = queue.removeFirst()
    phase = .speaking
    speakingEntryId = item.entryId
    speakingText = item.text
    speakingSnippet = Self.snippet(item.text)
    if let entryId = item.entryId {
      lastPlayedEntryId = entryId
    }
    let id = generation
    let options = VoiceSpeakOptions(
      language: item.language, rate: speechRate, voiceIdentifier: item.voice,
      keepRecordingSession: handsFreeMode && !handsFreePaused
    )
    let finished: () -> Void = { [weak self] in
      guard let self, generation == id else { return }
      if !queue.isEmpty {
        stopAudio(keepSession: true)
        speakNext()
      } else if handsFreeMode, !handsFreePaused {
        finishHandsFreePlayback()
      } else {
        stopAudio()
      }
    }
    do {
      try audio.speak(item.text, options: options, finished: finished)
      publishNowPlaying()
    } catch {
      fail(error)
    }
  }

  func publishNowPlaying() {
    guard isReadingAloud else { return }
    let session = detail.session
    let agent = session.map { AgentIdentity(session: $0).name } ?? "Agent"
    let info = NowPlayingInfo(
      title: session?.title ?? "Tamok",
      artist: "Tamok · \(agent)",
      position: positionLabel,
      rate: phase == .paused ? 0 : speechRate.rawValue
    )
    nowPlaying.update(info, commands: remoteCommands)
  }

  private var remoteCommands: RemoteCommands {
    RemoteCommands(
      play: { [weak self] in self?.remotePlay() },
      pause: { [weak self] in
        if self?.phase == .speaking {
          self?.togglePauseSpeaking()
        }
      },
      togglePlayPause: { [weak self] in
        guard let self else { return }
        if isReadingAloud {
          togglePauseSpeaking()
        } else {
          remotePlay()
        }
      },
      next: { [weak self] in self?.playNext() },
      previous: { [weak self] in self?.playPrevious() }
    )
  }

  private func remotePlay() {
    if phase == .paused {
      togglePauseSpeaking()
    } else if phase == .ready {
      playLatest()
    }
  }
}

/// The voice the user chose per reading language (Change Voice).
extension VoiceModel {
  /// The voice to read `language` with: the chosen one while installed, else nil (Automatic).
  func voice(for language: VoiceLanguage) -> String? {
    guard chosenVoices[language] != nil else { return nil }
    return voiceStore.resolved(for: language, installed: audio.installedVoices())
  }

  func installedVoices() -> [VoiceOption] {
    audio.installedVoices()
  }

  /// Keeps the choice on this phone; it applies from the next reply read.
  func chooseVoice(_ identifier: String?, for language: VoiceLanguage) {
    voiceStore.set(identifier, for: language)
    chosenVoices[language] = voiceStore.identifier(for: language)
  }

  /// Reads a short sample with `identifier` (nil: Automatic) so the user hears the voice before choosing it.
  func previewVoice(_ identifier: String?, for language: VoiceLanguage) {
    guard canPlay, !isDictating else { return }
    let sample = language == .norwegian
      ? "Hei! Slik høres svarene ut når Tamok leser dem høyt."
      : "Hi! This is how replies sound when Tamok reads them aloud."
    interrupt()
    queue.append(QueuedSpeech(text: sample, language: language, entryId: nil, voice: identifier))
    speakNext()
  }
}
