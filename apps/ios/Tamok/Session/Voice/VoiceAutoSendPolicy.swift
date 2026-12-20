import Foundation
import TamokProtocol

/// Per-device preferences for opt-in voice auto-send and AirPods hands-free conversation mode.
/// All auto-sending defaults to OFF: dictation fills the draft until the user taps Send unless explicitly opted in.
nonisolated struct VoiceAutoSendSettings: Equatable, Sendable {
  static let autoSendKey = "voiceAutoSendAfterDictation"
  static let countdownSecondsKey = "voiceAutoSendCountdownSeconds"
  static let silenceSecondsKey = "voiceSilenceEndpointSeconds"
  static let highQualityAirPodsKey = "voicePreferHighQualityAirPods"

  static let countdownChoices = [2, 3, 5]
  static let silenceChoices: [TimeInterval] = [1.2, 1.8, 2.5]

  /// When true, silence endpointing triggers a cancelable countdown before submitting dictated text.
  var autoSendAfterDictation: Bool
  /// Cancelable grace window in seconds before auto-send submits.
  var countdownSeconds: Int
  /// Trailing silence in seconds before silence endpointing finishes a spoken turn.
  var silenceEndpointSeconds: TimeInterval
  /// On iOS 26+, prefer `.bluetoothHighQualityRecording` with `.allowBluetoothHFP` fallback for AirPods capture.
  var preferHighQualityAirPods: Bool

  init(
    autoSendAfterDictation: Bool = false,
    countdownSeconds: Int = 3,
    silenceEndpointSeconds: TimeInterval = 1.8,
    preferHighQualityAirPods: Bool = false
  ) {
    self.autoSendAfterDictation = autoSendAfterDictation
    self.countdownSeconds = Self.clampedCountdown(countdownSeconds)
    self.silenceEndpointSeconds = Self.clampedSilence(silenceEndpointSeconds)
    self.preferHighQualityAirPods = preferHighQualityAirPods
  }

  static func load(from defaults: UserDefaults = .standard) -> Self {
    let autoSend = defaults.bool(forKey: autoSendKey)
    let rawCountdown = defaults.object(forKey: countdownSecondsKey) as? Int ?? 3
    let rawSilence = defaults.object(forKey: silenceSecondsKey) as? Double ?? 1.8
    let hq = defaults.object(forKey: highQualityAirPodsKey) as? Bool ?? false
    return Self(
      autoSendAfterDictation: autoSend,
      countdownSeconds: rawCountdown,
      silenceEndpointSeconds: rawSilence,
      preferHighQualityAirPods: hq
    )
  }

  func save(to defaults: UserDefaults = .standard) {
    defaults.set(autoSendAfterDictation, forKey: Self.autoSendKey)
    defaults.set(Self.clampedCountdown(countdownSeconds), forKey: Self.countdownSecondsKey)
    defaults.set(Self.clampedSilence(silenceEndpointSeconds), forKey: Self.silenceSecondsKey)
    defaults.set(preferHighQualityAirPods, forKey: Self.highQualityAirPodsKey)
  }

  static func clampedCountdown(_ value: Int) -> Int {
    countdownChoices.contains(value) ? value : 3
  }

  static func clampedSilence(_ value: TimeInterval) -> TimeInterval {
    silenceChoices.min { abs($0 - value) < abs($1 - value) } ?? 1.8
  }
}

/// Deterministic safety gate for voice auto-send and hands-free submission.
///
/// Tamok never approves tool permissions by voice, never auto-submits into a plain shell, never auto-submits
/// fewer than 3 words, and holds back destructive or cancelled phrases for explicit on-screen confirmation.
nonisolated enum VoiceSendGuard {
  static let minimumAutoSendWords = 3

  enum Decision: Equatable, Sendable {
    case autoSend
    case holdForReview(String)
  }

  static func evaluate(
    text: String,
    session: SessionSummary?,
    canCompose: Bool,
    canSend: Bool,
    isPlainShell: Bool = false
  ) -> Decision {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .holdForReview("Nothing was dictated.")
    }
    if let reason = sessionBlockReason(session: session, canCompose: canCompose, canSend: canSend) {
      return .holdForReview(reason)
    }
    if isPlainShell {
      return .holdForReview("Shell commands stay in draft — tap Send to run.")
    }
    if endsWithCancelPhrase(trimmed) {
      return .holdForReview("Cancelled by voice — kept in draft.")
    }
    if wordCount(trimmed) < minimumAutoSendWords {
      return .holdForReview("Short message kept in draft — tap Send to submit.")
    }
    if containsRiskyToken(trimmed) {
      return .holdForReview("High-risk wording detected — tap Send to confirm.")
    }
    return .autoSend
  }

  private static func sessionBlockReason(
    session: SessionSummary?,
    canCompose: Bool,
    canSend: Bool
  ) -> String? {
    if session?.pendingPermission != nil || session?.isPermissionPending == true {
      return "Approval required on screen — voice never approves prompts."
    }
    if let state = session?.state {
      switch state {
      case .idle, .done, .needsYou(reason: .input):
        break
      case .working:
        return "Agent is still working — tap Send to queue."
      case .failed:
        return "Session failed — review before sending."
      case .needsYou:
        return "Session needs attention on screen — kept in draft."
      case .unknown:
        return "Session state unknown — review before sending."
      }
    }
    guard canCompose, canSend else {
      return "Session cannot accept messages right now — kept in draft."
    }
    return nil
  }

  static func wordCount(_ text: String) -> Int {
    text.split { $0.isWhitespace || $0.isNewline }.count
  }

  static func endsWithCancelPhrase(_ text: String) -> Bool {
    let cleaned = text.lowercased()
      .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    let words = cleaned.split { $0.isWhitespace || $0.isNewline }.map(String.init)
    guard let last = words.last else { return false }
    if singleWordCancels.contains(last) {
      return true
    }
    if words.count >= 2 {
      let tail = words.suffix(2).joined(separator: " ")
      if twoWordCancels.contains(tail) {
        return true
      }
    }
    return false
  }

  static func containsRiskyToken(_ text: String) -> Bool {
    let lower = text.lowercased()
    for phrase in riskyPhrases where lower.contains(phrase) {
      return true
    }
    let words = lower.split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.map(String.init)
    return words.contains { riskyWords.contains($0) }
  }

  private static let singleWordCancels: Set<String> = [
    "cancel", "wait", "stop", "avbryt", "vent", "stopp",
  ]

  private static let twoWordCancels: Set<String> = [
    "never mind", "nevermind", "hold on", "ikke send", "la være",
  ]

  private static let riskyPhrases: [String] = [
    "rm -rf", "rm -fr", "reset --hard", "push --force", "force push", "force-push",
    "drop table", "drop database", "truncate table", "kill -9", "chmod 777",
    "delete branch", "slett branch", "slett alt", "tvangspush",
    "--dangerously", "--yolo",
  ]

  private static let riskyWords: Set<String> = [
    "rm", "sudo", "slett", "tvangspush", "truncate", "chmod",
    "delete", "drop", "reset", "force", "-f", "--force",
  ]
}

/// Tamok-owned silence and safety-cap endpoint detector.
///
/// Apple's `SpeechDetector` (iOS 26 / macOS 26) does not emit end-of-utterance events, so Tamok tracks audio energy
/// levels and transcript growth directly, extending the silence window when a phrase trails off mid-thought.
nonisolated struct VoiceEndpointDetector: Equatable, Sendable {
  static let speechLevelThreshold: Float = 0.24
  static let adaptiveFloorMargin: Float = 0.12
  static let noiseWindowSamples = 48
  static let incompletePhraseExtension: TimeInterval = 0.8
  static let maxSilentStartSeconds: TimeInterval = 60
  static let maxCaptureSeconds: TimeInterval = 600

  enum Action: Equatable, Sendable {
    case keepListening
    case endpoint
    case stopNoSpeech
    case stopMaxDuration
  }

  let startedAt: Date
  private(set) var lastSpeechAt: Date
  private(set) var hasHeardSpeech = false
  private(set) var hasHeardWords = false
  private var lastText = ""
  private var recentLevels: [Float] = []

  init(startedAt: Date = Date()) {
    self.startedAt = startedAt
    lastSpeechAt = startedAt
  }

  /// Adaptive speech threshold: 10th percentile of recent ambient energy + margin, floored at `speechLevelThreshold`.
  var effectiveSpeechThreshold: Float {
    guard recentLevels.count >= 8 else { return Self.speechLevelThreshold }
    let sorted = recentLevels.sorted()
    let p10 = sorted[max(0, (sorted.count - 1) / 10)]
    return min(0.85, max(Self.speechLevelThreshold, p10 + Self.adaptiveFloorMargin))
  }

  mutating func recordLevel(_ level: Float, at now: Date = Date()) {
    if recentLevels.count >= Self.noiseWindowSamples {
      recentLevels.removeFirst()
    }
    recentLevels.append(level)
    if level >= effectiveSpeechThreshold {
      hasHeardSpeech = true
      lastSpeechAt = now
    }
  }

  mutating func recordWords(_ text: String, at now: Date = Date()) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != lastText else { return }
    lastText = trimmed
    hasHeardSpeech = true
    hasHeardWords = true
    lastSpeechAt = now
  }

  func evaluate(currentText: String, silenceThreshold: TimeInterval, at now: Date = Date()) -> Action {
    let totalElapsed = now.timeIntervalSince(startedAt)
    if totalElapsed >= Self.maxCaptureSeconds {
      return .stopMaxDuration
    }
    if !hasHeardWords {
      return totalElapsed >= Self.maxSilentStartSeconds ? .stopNoSpeech : .keepListening
    }
    guard hasHeardSpeech else { return .keepListening }
    let effectiveThreshold = silenceThreshold
      + (Self.endsWithIncompletePhrase(currentText) ? Self.incompletePhraseExtension : 0)
    if now.timeIntervalSince(lastSpeechAt) >= effectiveThreshold {
      return .endpoint
    }
    return .keepListening
  }

  static func endsWithIncompletePhrase(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if let lastChar = trimmed.last, ",;:…-".contains(lastChar) {
      return true
    }
    let cleaned = trimmed.lowercased()
      .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
    guard let lastWord = cleaned.split(whereSeparator: { $0.isWhitespace }).last else { return false }
    return trailingConnectors.contains(String(lastWord))
  }

  private static let trailingConnectors: Set<String> = [
    "and", "or", "but", "the", "a", "an", "to", "for", "with", "of", "in", "on", "at", "that", "if",
    "uh", "um", "umm", "uhh", "like", "so", "because",
    "og", "eller", "men", "til", "for", "med", "av", "i", "på", "at", "hvis", "som",
    "eh", "ehm", "liksom", "altså", "fordi",
  ]
}
