import AVFoundation
import Foundation
import Observation

/// Dictation and Read Aloud language on macOS (`en-US` or `nb-NO`, both supported on-device).
nonisolated enum WorkspaceVoiceLanguage: String, CaseIterable, Identifiable, Sendable {
  case english = "en-US"
  case norwegian = "nb-NO"

  var id: String {
    rawValue
  }

  var name: String {
    self == .norwegian ? "Norsk (bokmål)" : "English"
  }

  var shortCode: String {
    self == .norwegian ? "NO" : "EN"
  }

  var toggled: Self {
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

/// Collision-safe in-window voice trigger presets. Unassigned by default so Tamok Workspace never conflicts with
/// macOS Dictation (`Fn×2` / mic key), Wispr Flow (`Fn` / `Fn+Space`), Superwhisper (`⌥Space`), or Claude Code
/// (`Space` / `Esc`).
nonisolated enum WorkspaceVoiceShortcut: String, CaseIterable, Identifiable, Sendable {
  case none
  case rightOptionHold
  case controlOptionSpace
  case commandShiftV

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .none: "Unassigned (button / menu only)"
    case .rightOptionHold: "Right ⌥ (hold to talk, double-tap to toggle)"
    case .controlOptionSpace: "⌃⌥Space (toggle in window)"
    case .commandShiftV: "⌘⇧V (toggle in window)"
    }
  }

  var shortBadge: String? {
    switch self {
    case .none: nil
    case .rightOptionHold: "Right ⌥"
    case .controlOptionSpace: "⌃⌥Space"
    case .commandShiftV: "⌘⇧V"
    }
  }
}

nonisolated enum WorkspaceVoiceSpeechRate: Double, CaseIterable, Identifiable, Sendable {
  case normal = 1.0
  case brisk = 1.25
  case fast = 1.5

  var id: Double {
    rawValue
  }

  var label: String {
    switch self {
    case .normal: "1×"
    case .brisk: "1.25×"
    case .fast: "1.5×"
    }
  }

  var next: Self {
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

/// Persisted preferences for Tamok Workspace's opt-in built-in voice dictation, auto-send, and Read Aloud.
///
/// Everything starts OFF by default (`enabled == false`, `shortcut == .none`, `autoSend == false`,
/// `readAloud == false`) so users who prefer Wispr Flow, Superwhisper, or macOS Dictation see zero interference.
@Observable
final class WorkspaceVoiceSettings {
  static let enabledKey = "workspace.voice.enabled"
  static let shortcutKey = "workspace.voice.shortcut"
  static let languageKey = "workspace.voice.language"
  static let preferBuiltInMicKey = "workspace.voice.preferBuiltInMic"
  static let autoSendKey = "workspace.voice.autoSend"
  static let countdownSecondsKey = "workspace.voice.countdownSeconds"
  static let silenceSecondsKey = "workspace.voice.silenceSeconds"
  static let readAloudKey = "workspace.voice.readAloud"
  static let speechRateKey = "workspace.voice.speechRate"

  static let countdownChoices = [2, 3, 5]
  static let silenceChoices: [TimeInterval] = [1.2, 1.8, 2.5]

  private static var sharedStores: [ObjectIdentifier: WorkspaceVoiceSettings] = [:]

  static func shared(for defaults: UserDefaults = .standard) -> WorkspaceVoiceSettings {
    let key = ObjectIdentifier(defaults)
    if let existing = sharedStores[key] {
      return existing
    }
    let created = WorkspaceVoiceSettings(defaults: defaults)
    sharedStores[key] = created
    return created
  }

  private let defaults: UserDefaults

  var enabled: Bool {
    didSet { defaults.set(enabled, forKey: Self.enabledKey) }
  }

  var shortcut: WorkspaceVoiceShortcut {
    didSet { defaults.set(shortcut.rawValue, forKey: Self.shortcutKey) }
  }

  var language: WorkspaceVoiceLanguage {
    didSet { defaults.set(language.rawValue, forKey: Self.languageKey) }
  }

  /// Prefer the built-in Mac microphone while AirPods play so macOS never drops Bluetooth stereo A2DP to HFP.
  var preferBuiltInMic: Bool {
    didSet { defaults.set(preferBuiltInMic, forKey: Self.preferBuiltInMicKey) }
  }

  var autoSend: Bool {
    didSet { defaults.set(autoSend, forKey: Self.autoSendKey) }
  }

  var countdownSeconds: Int {
    didSet { defaults.set(Self.clampedCountdown(countdownSeconds), forKey: Self.countdownSecondsKey) }
  }

  var silenceSeconds: TimeInterval {
    didSet { defaults.set(Self.clampedSilence(silenceSeconds), forKey: Self.silenceSecondsKey) }
  }

  var readAloud: Bool {
    didSet { defaults.set(readAloud, forKey: Self.readAloudKey) }
  }

  var speechRate: WorkspaceVoiceSpeechRate {
    didSet { defaults.set(speechRate.rawValue, forKey: Self.speechRateKey) }
  }

  init(defaults: UserDefaults = .standard, locale: Locale = .current) {
    self.defaults = defaults
    enabled = Self.readBool(defaults, key: Self.enabledKey, defaultValue: false)
    shortcut = defaults.string(forKey: Self.shortcutKey).flatMap(WorkspaceVoiceShortcut.init(rawValue:)) ?? .none
    language = defaults.string(forKey: Self.languageKey).flatMap(WorkspaceVoiceLanguage.init(rawValue:))
      ?? WorkspaceVoiceLanguage(locale: locale)
    preferBuiltInMic = Self.readBool(defaults, key: Self.preferBuiltInMicKey, defaultValue: true)
    autoSend = Self.readBool(defaults, key: Self.autoSendKey, defaultValue: false)
    let rawCountdown = defaults.object(forKey: Self.countdownSecondsKey) as? Int ?? 3
    countdownSeconds = Self.clampedCountdown(rawCountdown)
    let rawSilence = defaults.object(forKey: Self.silenceSecondsKey) as? Double ?? 1.8
    silenceSeconds = Self.clampedSilence(rawSilence)
    readAloud = Self.readBool(defaults, key: Self.readAloudKey, defaultValue: false)
    let rawRate = defaults.object(forKey: Self.speechRateKey) as? Double ?? 1.0
    speechRate = WorkspaceVoiceSpeechRate(rawValue: rawRate) ?? .normal
  }

  static func clampedCountdown(_ value: Int) -> Int {
    countdownChoices.contains(value) ? value : 3
  }

  static func clampedSilence(_ value: TimeInterval) -> TimeInterval {
    silenceChoices.min { abs($0 - value) < abs($1 - value) } ?? 1.8
  }

  private static func readBool(_ defaults: UserDefaults, key: String, defaultValue: Bool) -> Bool {
    guard defaults.object(forKey: key) != nil else { return defaultValue }
    return defaults.bool(forKey: key)
  }
}
