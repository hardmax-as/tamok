import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os
import Speech

nonisolated enum WorkspaceVoiceRecognitionEvent: Sendable {
  case words(String, final: Bool)
  case level(Float)
  case failed(String)
}

nonisolated enum WorkspaceVoiceCue: Equatable, Sendable {
  case listening
  case countdown
  case sent
  case blocked
}

struct WorkspaceVoiceError: LocalizedError {
  let message: String
  var errorDescription: String? {
    message
  }
}

protocol WorkspaceVoiceAudioClient: AnyObject {
  var onInputMuted: ((Bool) -> Void)? { get set }
  func authorize(_ language: WorkspaceVoiceLanguage) async throws
  func listen(
    _ language: WorkspaceVoiceLanguage,
    contextualStrings: [String],
    preferBuiltInMic: Bool
  ) throws -> AsyncStream<WorkspaceVoiceRecognitionEvent>
  func finishListening()
  func speak(
    _ text: String,
    language: WorkspaceVoiceLanguage,
    rate: WorkspaceVoiceSpeechRate,
    finished: @escaping () -> Void
  ) throws
  func stopSpeaking()
  func playCue(_ cue: WorkspaceVoiceCue)
  func stopAll()
}

/// Live macOS speech & Core Audio driver.
///
/// Key AirPods A2DP protections (verified on macOS 26 / Xcode 27.3):
/// 1. Never keeps an idle `AVAudioEngine` allocated and never touches `.outputNode` / `.mainMixerNode`.
/// 2. Pins input to the built-in Mac microphone via Core Audio (`kAudioDeviceTransportTypeBuiltIn`) when
///    `preferBuiltInMic` is enabled, keeping AirPods playback in pure stereo A2DP while dictating.
/// 3. Uses output-only `AVSpeechSynthesizer` + `AVAudioRoutingArbiter.shared.begin(category: .playback)` for
///    Read Aloud and calls `.leave()` immediately on completion.
final class MacVoiceAudioClient: NSObject, WorkspaceVoiceAudioClient, AVSpeechSynthesizerDelegate {
  var onInputMuted: ((Bool) -> Void)?
  private var engine: AVAudioEngine?
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var recognition: SFSpeechRecognitionTask?
  private var tapInstalled = false
  private let synth = AVSpeechSynthesizer()
  private var utteranceID: ObjectIdentifier?
  private var finished: (() -> Void)?
  private var routingArbitrationActive = false
  private var earconPlayer: AVAudioPlayer?
  private var earconCache: [WorkspaceVoiceCue: Data] = [:]

  override init() {
    super.init()
    synth.delegate = self
  }

  private func localRecognizer(_ language: WorkspaceVoiceLanguage) throws -> SFSpeechRecognizer {
    guard let locale = SFSpeechRecognizer.supportedLocales().first(where: language.matches),
          let recognizer = SFSpeechRecognizer(locale: locale), language.matches(recognizer.locale),
          recognizer.supportsOnDeviceRecognition, recognizer.isAvailable
    else {
      throw WorkspaceVoiceError(message: "On-device speech recognition is unavailable for \(language.name).")
    }
    return recognizer
  }

  func authorize(_ language: WorkspaceVoiceLanguage) async throws {
    _ = try localRecognizer(language)
    let speech = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status) }
    }
    guard speech == .authorized else {
      throw WorkspaceVoiceError(
        message: "Allow Speech Recognition for Tamok Workspace in System Settings → Privacy & Security."
      )
    }
    try Task.checkCancellation()
    guard await AVAudioApplication.requestRecordPermission() else {
      throw WorkspaceVoiceError(
        message: "Allow Microphone access for Tamok Workspace in System Settings → Privacy & Security."
      )
    }
  }

  func listen(
    _ language: WorkspaceVoiceLanguage,
    contextualStrings: [String],
    preferBuiltInMic: Bool
  ) throws -> AsyncStream<WorkspaceVoiceRecognitionEvent> {
    let recognizer = try localRecognizer(language)
    tearDownListening()
    stopSpeaking()
    installMuteHandler()

    // Instantiate AVAudioEngine strictly on demand and touch only inputNode (never outputNode/mainMixerNode).
    let engine = AVAudioEngine()
    let input = engine.inputNode
    if preferBuiltInMic, let builtIn = Self.builtInInputDeviceID() {
      Self.pinInputDevice(builtIn, on: input)
    }
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      clearMuteHandler()
      throw WorkspaceVoiceError(message: "No microphone input is available on this Mac.")
    }

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.addsPunctuation = true
    if !contextualStrings.isEmpty {
      request.contextualStrings = Array(contextualStrings.prefix(80))
    }
    self.engine = engine
    self.request = request
    self.recognizer = recognizer
    let (stream, output) = AsyncStream<WorkspaceVoiceRecognitionEvent>.makeStream()
    recognition = recognizer.recognitionTask(with: request) { @Sendable result, error in
      if let result {
        output.yield(.words(result.bestTranscription.formattedString, final: result.isFinal))
      }
      if let error {
        output.yield(.failed(error.localizedDescription))
      }
      if result?.isFinal == true || error != nil {
        output.finish()
      }
    }
    Self.installTap(input, sampleRate: format.sampleRate, request: request, output: output)
    tapInstalled = true
    do {
      engine.prepare()
      try engine.start()
    } catch {
      output.finish()
      tearDownListening()
      throw error
    }
    return stream
  }

  func finishListening() {
    if tapInstalled {
      engine?.inputNode.removeTap(onBus: 0)
      tapInstalled = false
    }
    engine?.stop()
    engine?.reset()
    engine = nil
    request?.endAudio()
    clearMuteHandler()
  }

  private func tearDownListening() {
    finishListening()
    recognition?.cancel()
    recognition = nil
    request = nil
    recognizer = nil
  }

  func speak(
    _ text: String,
    language: WorkspaceVoiceLanguage,
    rate: WorkspaceVoiceSpeechRate,
    finished: @escaping () -> Void
  ) throws {
    tearDownListening()
    guard let voice = Self.bestVoice(for: language) else {
      throw WorkspaceVoiceError(message: "No \(language.name) voice is installed in macOS Spoken Content.")
    }
    beginPlaybackArbitration()
    synth.stopSpeaking(at: .immediate)
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    utterance.rate = rate.utteranceRate
    self.finished = finished
    utteranceID = ObjectIdentifier(utterance)
    synth.speak(utterance)
  }

  func stopSpeaking() {
    utteranceID = nil
    finished = nil
    if synth.isSpeaking || synth.isPaused {
      synth.stopSpeaking(at: .immediate)
    }
    leavePlaybackArbitration()
  }

  func stopAll() {
    tearDownListening()
    stopSpeaking()
  }

  func playCue(_ cue: WorkspaceVoiceCue) {
    let wav = earconCache[cue] ?? Self.synthesizeWAV(for: cue)
    earconCache[cue] = wav
    guard let player = try? AVAudioPlayer(data: wav) else { return }
    player.volume = 0.22
    player.prepareToPlay()
    earconPlayer = player
    player.play()
  }

  nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in
      guard id == self.utteranceID else { return }
      self.utteranceID = nil
      let completion = self.finished
      self.finished = nil
      self.leavePlaybackArbitration()
      completion?()
    }
  }

  private func beginPlaybackArbitration() {
    guard !routingArbitrationActive else { return }
    routingArbitrationActive = true
    AVAudioRoutingArbiter.shared.begin(category: .playback) { _, _ in }
  }

  private func leavePlaybackArbitration() {
    guard routingArbitrationActive else { return }
    routingArbitrationActive = false
    AVAudioRoutingArbiter.shared.leave()
  }

  private func installMuteHandler() {
    try? AVAudioApplication.shared.setInputMuteStateChangeHandler { [weak self] shouldMute in
      Task { @MainActor in
        self?.onInputMuted?(shouldMute)
      }
      return true
    }
  }

  private func clearMuteHandler() {
    try? AVAudioApplication.shared.setInputMuteStateChangeHandler(nil)
  }

  private nonisolated static func installTap(
    _ input: AVAudioInputNode,
    sampleRate: Double,
    request: SFSpeechAudioBufferRecognitionRequest,
    output: AsyncStream<WorkspaceVoiceRecognitionEvent>.Continuation
  ) {
    let interval = AVAudioFrameCount(max(512, sampleRate / 24.0))
    let frames = OSAllocatedUnfairLock<AVAudioFrameCount>(initialState: 0)
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
      request.append(buffer)
      let frameLength = buffer.frameLength
      let emit = frames.withLock { count -> Bool in
        count += frameLength
        guard count >= interval else { return false }
        count = 0
        return true
      }
      if emit {
        output.yield(.level(normalizedLevel(from: buffer)))
      }
    }
  }

  private nonisolated static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Float {
    guard let channel = buffer.floatChannelData?.pointee else { return 0.08 }
    let count = Int(buffer.frameLength)
    guard count > 0 else { return 0.08 }
    var sum: Float = 0
    for i in 0 ..< count {
      let s = channel[i]
      sum += s * s
    }
    let rms = sqrt(sum / Float(count))
    let db = 20 * log10(max(rms, 1e-5))
    return min(1, max(0.08, (db + 52) / 44))
  }
}
