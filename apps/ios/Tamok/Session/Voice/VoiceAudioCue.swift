import AVFoundation
import UIKit

/// Short non-intrusive tactile/audio cues for voice state transitions (synthesized earcons + haptics).
nonisolated enum VoiceAudioCue: Equatable, Sendable {
  case listening
  case countdown
  case sent
  case blocked
}

/// Retains the active short-lived `AVAudioPlayer` so synthesized earcons finish cleanly on the app's audio session
/// without relying on undocumented system sound IDs.
enum VoiceEarconPlayer {
  private static var activePlayer: AVAudioPlayer?
  private static var cache: [VoiceAudioCue: Data] = [:]

  static func play(_ cue: VoiceAudioCue) {
    let wav = cache[cue] ?? Self.synthesizeWAV(for: cue)
    cache[cue] = wav
    guard let player = try? AVAudioPlayer(data: wav) else { return }
    player.volume = 0.25
    player.prepareToPlay()
    activePlayer = player
    player.play()
  }

  private static func synthesizeWAV(for cue: VoiceAudioCue) -> Data {
    let notes: [(hz: Double, duration: Double)] = switch cue {
    case .listening: [(523.25, 0.055), (659.25, 0.075)]
    case .countdown: [(440.0, 0.05)]
    case .sent: [(587.33, 0.05), (880.0, 0.08)]
    case .blocked: [(392.0, 0.065), (311.13, 0.095)]
    }
    let sampleRate = 24000
    var pcm = Data()
    for note in notes {
      let count = Int(Double(sampleRate) * note.duration)
      let fade = max(1, count / 6)
      for i in 0 ..< count {
        let env = if i < fade {
          Double(i) / Double(fade)
        } else if i > count - fade {
          Double(count - i) / Double(fade)
        } else {
          1.0
        }
        let sample = sin(2.0 * .pi * note.hz * Double(i) / Double(sampleRate)) * env * 0.45
        var int16 = Int16(max(-1, min(1, sample)) * Double(Int16.max)).littleEndian
        withUnsafeBytes(of: &int16) { pcm.append(contentsOf: $0) }
      }
    }
    return wavContainer(pcm: pcm, sampleRate: UInt32(sampleRate))
  }

  private static func wavContainer(pcm: Data, sampleRate: UInt32) -> Data {
    var out = Data()
    let dataSize = UInt32(pcm.count)
    let chunkSize = 36 + dataSize
    let byteRate = sampleRate * 2
    out.append(contentsOf: "RIFF".utf8)
    appendLE(chunkSize, to: &out)
    out.append(contentsOf: "WAVEfmt ".utf8)
    appendLE(UInt32(16), to: &out)
    appendLE(UInt16(1), to: &out)
    appendLE(UInt16(1), to: &out)
    appendLE(sampleRate, to: &out)
    appendLE(byteRate, to: &out)
    appendLE(UInt16(2), to: &out)
    appendLE(UInt16(16), to: &out)
    out.append(contentsOf: "data".utf8)
    appendLE(dataSize, to: &out)
    out.append(pcm)
    return out
  }

  private static func appendLE(_ value: some FixedWidthInteger, to data: inout Data) {
    var le = value.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }
}

extension DeviceVoiceAudio {
  /// Pure guard verified before `installTap(onBus:bufferSize:format:block:)` so AVFAudio never throws an
  /// uncaught Objective-C exception when a route change or interruption leaves the input bus without a format.
  nonisolated static func hasValidInputFormat(
    inputAvailable: Bool,
    inputSampleRate: Double,
    inputChannelCount: AVAudioChannelCount,
    outputSampleRate: Double,
    outputChannelCount: AVAudioChannelCount
  ) -> Bool {
    inputAvailable && inputSampleRate > 0 && inputChannelCount > 0 && outputSampleRate > 0 && outputChannelCount > 0
  }

  nonisolated static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Float {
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
    // Map -52 dB (quiet room) ... -8 dB (clear voice) onto 0.08 ... 1.0.
    let normalized = (db + 52) / 44
    return min(1, max(0.08, normalized))
  }

  /// Configures the recording session: on iOS 26+, tries `.bluetoothHighQualityRecording` (requires `.default` mode)
  /// with `.allowBluetoothHFP` fallback for opt-in one-shot dictation; hands-free keeps deterministic low-latency HFP.
  func activateListeningSession(highQualityBluetooth: Bool) throws {
    if highQualityBluetooth {
      let options: AVAudioSession.CategoryOptions = [
        .defaultToSpeaker, .allowBluetoothHFP, .bluetoothHighQualityRecording,
      ]
      do {
        try activate(.playAndRecord, mode: .default, options: options)
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        return
      } catch {
        // Fall back to deterministic `.measurement` + HFP on routes or simulators that decline HQ Bluetooth.
      }
    }
    try activate(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
    try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
  }

  func playCue(_ cue: VoiceAudioCue) {
    switch cue {
    case .listening:
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
    case .countdown:
      UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    case .sent:
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    case .blocked:
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
    VoiceEarconPlayer.play(cue)
  }
}
