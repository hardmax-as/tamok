import AVFoundation

/// Voice lookup for Read Aloud: the best installed voice per language, and the list the voice picker shows.
extension DeviceVoiceAudio {
  /// Picks the highest-quality installed Apple voice by explicit identifier (working around iOS 26 language lookup
  /// quirks and Apple's `no-NO` vs `nb-NO` tagging for Norwegian Bokmål).
  static func bestInstalledVoice(for language: VoiceLanguage) -> AVSpeechSynthesisVoice? {
    let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
      $0.identifier.hasPrefix("com.apple.") && language.matches(Locale(identifier: $0.language))
    }
    guard !candidates.isEmpty else { return nil }
    let preferredID = AVSpeechSynthesisVoice(language: language.rawValue)?.identifier
    let best = candidates.max { lhs, rhs in
      let lq = qualityRank(lhs.quality)
      let rq = qualityRank(rhs.quality)
      if lq != rq {
        return lq < rq
      }
      let lPref = lhs.identifier == preferredID ? 1 : 0
      let rPref = rhs.identifier == preferredID ? 1 : 0
      return lPref < rPref
    }
    return best.flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) } ?? best
  }

  static func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
    switch quality {
    case .premium: 3
    case .enhanced: 2
    case .default: 1
    @unknown default: 0
    }
  }

  /// Installed system voices, without novelty voices and Personal Voice (which needs its own authorization).
  func installedVoices() -> [VoiceOption] {
    AVSpeechSynthesisVoice.speechVoices().compactMap { voice in
      guard !voice.voiceTraits.contains(.isNoveltyVoice), !voice.voiceTraits.contains(.isPersonalVoice) else {
        return nil
      }
      let quality: VoiceOption.Quality = switch voice.quality {
      case .premium: .premium
      case .enhanced: .enhanced
      default: .standard
      }
      return VoiceOption(id: voice.identifier, name: voice.name, language: voice.language, quality: quality)
    }
  }
}
