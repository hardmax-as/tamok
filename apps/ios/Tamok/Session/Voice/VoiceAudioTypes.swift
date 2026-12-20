import AVFoundation
import Foundation

enum VoiceLanguage: String, CaseIterable, Sendable {
  case english = "en-US"
  case norwegian = "nb-NO"

  var name: String {
    self == .norwegian ? "Norsk (bokmål)" : "English"
  }

  var shortCode: String {
    self == .norwegian ? "NO" : "EN"
  }

  var toggled: VoiceLanguage {
    self == .norwegian ? .english : .norwegian
  }

  func matches(_ locale: Locale) -> Bool {
    let code = locale.language.languageCode?.identifier
    switch self {
    case .english: return code == "en" && locale.region?.identifier == "US"
    case .norwegian: return (code == "nb" || code == "no") && locale.region?.identifier == "NO"
    }
  }

  init(locale: Locale) {
    self = ["nb", "no", "nn"].contains(locale.language.languageCode?.identifier) ? .norwegian : .english
  }
}

enum VoiceSpeechRate: Double, CaseIterable, Sendable {
  case normal = 1.0
  case brisk = 1.25
  case fast = 1.5

  var label: String {
    switch self {
    case .normal: "1×"
    case .brisk: "1.25×"
    case .fast: "1.5×"
    }
  }

  var next: VoiceSpeechRate {
    switch self {
    case .normal: .brisk
    case .brisk: .fast
    case .fast: .normal
    }
  }

  var utteranceRate: Float {
    let base = AVSpeechUtteranceDefaultSpeechRate
    let scaled: Float = switch self {
    case .normal: base
    case .brisk: base + (AVSpeechUtteranceMaximumSpeechRate - base) * 0.22
    case .fast: base + (AVSpeechUtteranceMaximumSpeechRate - base) * 0.42
    }
    return min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, scaled))
  }
}

nonisolated enum VoiceRecognitionEvent: Sendable {
  case words(String, final: Bool)
  case level(Float)
  case failed
}

nonisolated struct VoiceSpeakOptions: Equatable, Sendable {
  var language: VoiceLanguage
  var rate: VoiceSpeechRate = .normal
  var voiceIdentifier: String?
  /// Keeps an active `.playAndRecord` session alive while speaking so Lock Screen hands-free can resume capture.
  var keepRecordingSession = false
}

protocol VoiceAudio: AnyObject {
  func authorize(_ language: VoiceLanguage) async throws
  func listen(_ language: VoiceLanguage) throws -> AsyncStream<VoiceRecognitionEvent>
  func listen(_ language: VoiceLanguage, contextualStrings: [String]) throws -> AsyncStream<VoiceRecognitionEvent>
  func listen(
    _ language: VoiceLanguage,
    contextualStrings: [String],
    highQualityBluetooth: Bool
  ) throws -> AsyncStream<VoiceRecognitionEvent>
  func finishListening()
  /// Ends active capture without deactivating `AVAudioSession`, preserving foreground recording rights while locked.
  func pauseCaptureKeepingSession()
  func speak(_ text: String, language: VoiceLanguage, finished: @escaping () -> Void) throws
  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate: VoiceSpeechRate,
    finished: @escaping () -> Void
  ) throws
  /// Speaks with the voice the user chose (`AVSpeechSynthesisVoice.identifier`); nil or an uninstalled voice falls
  /// back to the best installed voice for `language`.
  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate: VoiceSpeechRate,
    voiceIdentifier: String?,
    finished: @escaping () -> Void
  ) throws
  /// Speaks using structured options, including keeping a hands-free recording session active while locked.
  func speak(_ text: String, options: VoiceSpeakOptions, finished: @escaping () -> Void) throws
  func pauseSpeaking()
  func resumeSpeaking()
  /// Stops the current utterance but keeps the audio session active, so Previous/Next and queued replies continue
  /// while the phone is locked.
  func stopSpeaking()
  /// Installed system voices for the voice picker.
  func installedVoices() -> [VoiceOption]
  func playCue(_ cue: VoiceAudioCue)
  func stop()
}

extension VoiceAudio {
  func listen(_ language: VoiceLanguage, contextualStrings _: [String]) throws -> AsyncStream<VoiceRecognitionEvent> {
    try listen(language)
  }

  func listen(
    _ language: VoiceLanguage,
    contextualStrings: [String],
    highQualityBluetooth _: Bool
  ) throws -> AsyncStream<VoiceRecognitionEvent> {
    try listen(language, contextualStrings: contextualStrings)
  }

  func pauseCaptureKeepingSession() {
    finishListening()
  }

  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate _: VoiceSpeechRate,
    finished: @escaping () -> Void
  ) throws {
    try speak(text, language: language, finished: finished)
  }

  func speak(
    _ text: String,
    language: VoiceLanguage,
    rate: VoiceSpeechRate,
    voiceIdentifier _: String?,
    finished: @escaping () -> Void
  ) throws {
    try speak(text, language: language, rate: rate, finished: finished)
  }

  func speak(_ text: String, options: VoiceSpeakOptions, finished: @escaping () -> Void) throws {
    try speak(
      text, language: options.language, rate: options.rate, voiceIdentifier: options.voiceIdentifier,
      finished: finished
    )
  }

  func pauseSpeaking() {}
  func resumeSpeaking() {}
  func stopSpeaking() {
    stop()
  }

  func installedVoices() -> [VoiceOption] {
    []
  }

  func playCue(_: VoiceAudioCue) {}
}

struct VoiceError: LocalizedError {
  let message: String
  var errorDescription: String? {
    message
  }
}
