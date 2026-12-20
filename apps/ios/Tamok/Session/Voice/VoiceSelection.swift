import Foundation

/// One installed system voice the user may choose for Read Aloud.
nonisolated struct VoiceOption: Identifiable, Equatable, Sendable {
  enum Quality: Int, Comparable, Sendable {
    case standard = 1, enhanced, premium

    static func < (lhs: Quality, rhs: Quality) -> Bool {
      lhs.rawValue < rhs.rawValue
    }

    var label: String? {
      switch self {
      case .standard: nil
      case .enhanced: "Enhanced"
      case .premium: "Premium"
      }
    }
  }

  /// `AVSpeechSynthesisVoice.identifier`.
  let id: String
  let name: String
  /// BCP 47 tag, such as `en-US` or `nb-NO`.
  let language: String
  let quality: Quality

  var locale: Locale {
    Locale(identifier: language)
  }
}

/// The voice list in the picker: the reading language's own voices first, best quality first.
enum VoiceCatalog {
  struct Section: Identifiable, Equatable {
    let title: String
    let options: [VoiceOption]
    var id: String {
      title
    }
  }

  static func sections(for language: VoiceLanguage, voices: [VoiceOption]) -> [Section] {
    let code = language == .norwegian ? ["nb", "no", "nn"] : ["en"]
    var exact: [VoiceOption] = []
    var related: [VoiceOption] = []
    var other: [VoiceOption] = []
    for voice in voices {
      if language.matches(voice.locale) {
        exact.append(voice)
      } else if code.contains(voice.locale.language.languageCode?.identifier ?? "") {
        related.append(voice)
      } else {
        other.append(voice)
      }
    }
    let family = language == .norwegian ? "Norwegian" : "English"
    return [
      Section(title: language.name, options: exact.sorted(by: bestFirst)),
      Section(title: "Other \(family) voices", options: related.sorted(by: bestFirst)),
      Section(title: "Other languages", options: other.sorted { lhs, rhs in
        lhs.language == rhs.language ? bestFirst(lhs, rhs) : lhs.language < rhs.language
      }),
    ].filter { !$0.options.isEmpty }
  }

  /// Premium, then Enhanced, then the standard voices; by name within each.
  static func bestFirst(_ lhs: VoiceOption, _ rhs: VoiceOption) -> Bool {
    if lhs.quality != rhs.quality {
      return lhs.quality > rhs.quality
    }
    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
  }
}

/// The chosen voice per reading language, kept on this phone. Nil means Automatic: the best installed voice.
struct VoiceSelectionStore {
  let defaults: UserDefaults

  static func key(for language: VoiceLanguage) -> String {
    "voiceIdentifier." + language.rawValue
  }

  func identifier(for language: VoiceLanguage) -> String? {
    defaults.string(forKey: Self.key(for: language)).flatMap { $0.isEmpty ? nil : $0 }
  }

  func set(_ identifier: String?, for language: VoiceLanguage) {
    if let identifier, !identifier.isEmpty {
      defaults.set(identifier, forKey: Self.key(for: language))
    } else {
      defaults.removeObject(forKey: Self.key(for: language))
    }
  }

  /// The stored voice while it is still installed; nil (Automatic) once the user removed it in iOS Settings.
  func resolved(for language: VoiceLanguage, installed: [VoiceOption]) -> String? {
    guard let stored = identifier(for: language), installed.contains(where: { $0.id == stored }) else { return nil }
    return stored
  }

  /// Every language's choice, for the model's observable copy.
  func all() -> [VoiceLanguage: String] {
    var chosen: [VoiceLanguage: String] = [:]
    for language in VoiceLanguage.allCases {
      chosen[language] = identifier(for: language)
    }
    return chosen
  }
}
