import AVFoundation
import os
import Speech

final class DeviceVoiceAudio: NSObject, VoiceAudio, AVSpeechSynthesizerDelegate {
  private var engine: AVAudioEngine?
  private let synth = AVSpeechSynthesizer()
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var recognition: SFSpeechRecognitionTask?
  private var tapInstalled = false
  private var activated = false
  private var activeCategory: AVAudioSession.Category?
  private var activeMode: AVAudioSession.Mode?
  private var activeOptions: AVAudioSession.CategoryOptions = []
  private var utteranceID: ObjectIdentifier?
  private var finished: (() -> Void)?

  override init() {
    super.init()
    synth.usesApplicationAudioSession = true
    synth.delegate = self
  }

  private func localRecognizer(_ language: VoiceLanguage) throws -> SFSpeechRecognizer {
    guard let locale = SFSpeechRecognizer.supportedLocales().first(where: language.matches),
          let recognizer = SFSpeechRecognizer(locale: locale), language.matches(recognizer.locale),
          recognizer.supportsOnDeviceRecognition, recognizer.isAvailable
    else {
      throw VoiceError(message: "On-device recognition is unavailable for \(language.name) on this iPhone.")
    }
    return recognizer
  }

  func authorize(_ language: VoiceLanguage) async throws {
    _ = try localRecognizer(language)
    let status = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status) }
    }
    guard status == .authorized else {
      throw VoiceError(message: "Allow Speech Recognition for Tamok in Settings to dictate.")
    }
    try Task.checkCancellation()
    guard await AVAudioApplication.requestRecordPermission() else {
      throw VoiceError(message: "Allow microphone access for Tamok in Settings to dictate.")
    }
  }

  func listen(_ language: VoiceLanguage) throws -> AsyncStream<VoiceRecognitionEvent> {
    try listen(language, contextualStrings: [], highQualityBluetooth: false)
  }

  func listen(_ language: VoiceLanguage, contextualStrings: [String]) throws -> AsyncStream<VoiceRecognitionEvent> {
    try listen(language, contextualStrings: contextualStrings, highQualityBluetooth: false)
  }

  func listen(
    _ language: VoiceLanguage,
    contextualStrings: [String],
    highQualityBluetooth: Bool
  ) throws -> AsyncStream<VoiceRecognitionEvent> {
    let recognizer = try localRecognizer(language)
    tearDownListening()
    synth.stopSpeaking(at: .immediate)
    try activateListeningSession(highQualityBluetooth: highQualityBluetooth)
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let inputFormat = input.inputFormat(forBus: 0)
    let outputFormat = input.outputFormat(forBus: 0)
    guard Self.hasValidInputFormat(
      inputAvailable: AVAudioSession.sharedInstance().isInputAvailable,
      inputSampleRate: inputFormat.sampleRate,
      inputChannelCount: inputFormat.channelCount,
      outputSampleRate: outputFormat.sampleRate,
      outputChannelCount: outputFormat.channelCount
    ) else {
      throw VoiceError(message: "No microphone is available.")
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
    let (stream, output) = AsyncStream<VoiceRecognitionEvent>.makeStream()
    recognition = recognizer.recognitionTask(with: request) { @Sendable result, error in
      if let result {
        output.yield(.words(result.bestTranscription.formattedString, final: result.isFinal))
      }
      if error != nil {
        output.yield(.failed)
      }
      if result?.isFinal == true || error != nil {
        output.finish()
      }
    }
    Self.installTap(input, sampleRate: outputFormat.sampleRate, request: request, output: output)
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

  /// The tap runs on the audio thread. Passing `format: nil` adopts the live bus format safely across route changes.
  private nonisolated static func installTap(
    _ input: AVAudioInputNode,
    sampleRate: Double,
    request: SFSpeechAudioBufferRecognitionRequest,
    output: AsyncStream<VoiceRecognitionEvent>.Continuation
  ) {
    let interval = AVAudioFrameCount(max(512, sampleRate / 24.0))
    let framesSinceEmit = OSAllocatedUnfairLock<AVAudioFrameCount>(initialState: 0)
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
      request.append(buffer)
      let frameLength = buffer.frameLength
      let shouldEmit = framesSinceEmit.withLock { count -> Bool in
        count += frameLength
        guard count >= interval else { return false }
        count = 0
        return true
      }
      if shouldEmit {
        output.yield(.level(normalizedLevel(from: buffer)))
      }
    }
  }

  func finishListening() {
    engine?.stop()
    if tapInstalled {
      engine?.inputNode.removeTap(onBus: 0)
      tapInstalled = false
    }
    engine?.reset()
    engine = nil
    request?.endAudio()
  }

  func pauseCaptureKeepingSession() {
    tearDownListening()
  }

  private func tearDownListening() {
    finishListening()
    recognition?.cancel()
    recognition = nil
    request = nil
    recognizer = nil
  }

  func speak(_ text: String, language: VoiceLanguage, finished: @escaping () -> Void) throws {
    try speak(text, options: VoiceSpeakOptions(language: language), finished: finished)
  }

  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate: VoiceSpeechRate,
    finished: @escaping () -> Void
  ) throws {
    try speak(text, options: VoiceSpeakOptions(language: language, rate: rate), finished: finished)
  }

  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate: VoiceSpeechRate,
    voiceIdentifier: String?,
    finished: @escaping () -> Void
  ) throws {
    try speak(
      text,
      options: VoiceSpeakOptions(language: language, rate: rate, voiceIdentifier: voiceIdentifier),
      finished: finished
    )
  }

  func speak(_ text: String, options: VoiceSpeakOptions, finished: @escaping () -> Void) throws {
    let chosen = options.voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
    guard let voice = chosen ?? Self.bestInstalledVoice(for: options.language) else {
      throw VoiceError(message: "No \(options.language.name) voice is available. Check Spoken Content in iOS Settings.")
    }
    if options.keepRecordingSession {
      tearDownListening()
      if !activated {
        try activateListeningSession(highQualityBluetooth: false)
      }
    } else {
      try activate(.playback, mode: .spokenAudio)
    }
    synth.stopSpeaking(at: .immediate)
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    utterance.rate = options.rate.utteranceRate
    self.finished = finished
    utteranceID = ObjectIdentifier(utterance)
    synth.speak(utterance)
  }

  func stopSpeaking() {
    utteranceID = nil
    finished = nil
    synth.stopSpeaking(at: .immediate)
  }

  func pauseSpeaking() {
    guard synth.isSpeaking, !synth.isPaused else { return }
    _ = synth.pauseSpeaking(at: .word)
  }

  func resumeSpeaking() {
    guard synth.isPaused else { return }
    _ = synth.continueSpeaking()
  }

  nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in
      guard id == self.utteranceID else { return }
      self.finished?()
    }
  }

  func activate(
    _ category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions = []
  ) throws {
    if activated, activeCategory == category, activeMode == mode, activeOptions == options {
      return
    }
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(category, mode: mode, options: options)
    try session.setActive(true)
    activated = true
    activeCategory = category
    activeMode = mode
    activeOptions = options
  }

  func stop() {
    tearDownListening()
    utteranceID = nil
    finished = nil
    synth.stopSpeaking(at: .immediate)
    if activated {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      activated = false
      activeCategory = nil
      activeMode = nil
      activeOptions = []
    }
  }
}
