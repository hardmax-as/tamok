import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

extension MacVoiceAudioClient {
  /// Returns the Core Audio device ID of the Mac's built-in microphone (if present) so AirPods stay in A2DP stereo.
  static func builtInInputDeviceID() -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
    ) == noErr, size > 0 else { return nil }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var devices = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices
    ) == noErr else { return nil }
    for device in devices where hasInputChannels(device) && transportType(device) == kAudioDeviceTransportTypeBuiltIn {
      return device
    }
    return nil
  }

  static func pinInputDevice(_ deviceID: AudioDeviceID, on input: AVAudioInputNode) {
    guard let unit = input.audioUnit else { return }
    var target = deviceID
    _ = AudioUnitSetProperty(
      unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
      &target, UInt32(MemoryLayout<AudioDeviceID>.size)
    )
  }

  private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamConfiguration,
      mScope: kAudioDevicePropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return false }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return false }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return list.contains { $0.mNumberChannels > 0 }
  }

  private static func transportType(_ deviceID: AudioDeviceID) -> UInt32 {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyTransportType,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var transport: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else { return 0 }
    return transport
  }

  static func bestVoice(for language: WorkspaceVoiceLanguage) -> AVSpeechSynthesisVoice? {
    let voices = AVSpeechSynthesisVoice.speechVoices().filter {
      let locale = Locale(identifier: $0.language)
      return language.matches(locale)
    }
    return voices.max { $0.quality.rawValue < $1.quality.rawValue }
      ?? AVSpeechSynthesisVoice(language: language.rawValue)
  }

  static func synthesizeWAV(for cue: WorkspaceVoiceCue) -> Data {
    let notes: [(hz: Double, duration: Double)] = switch cue {
    case .listening: [(523.25, 0.05), (659.25, 0.07)]
    case .countdown: [(440.0, 0.045)]
    case .sent: [(587.33, 0.05), (880.0, 0.08)]
    case .blocked: [(392.0, 0.06), (311.13, 0.09)]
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
        let sample = sin(2.0 * .pi * note.hz * Double(i) / Double(sampleRate)) * env * 0.4
        var int16 = Int16(max(-1, min(1, sample)) * Double(Int16.max)).littleEndian
        withUnsafeBytes(of: &int16) { pcm.append(contentsOf: $0) }
      }
    }
    var out = Data()
    let dataSize = UInt32(pcm.count)
    out.append(contentsOf: "RIFF".utf8)
    appendLE(36 + dataSize, to: &out)
    out.append(contentsOf: "WAVEfmt ".utf8)
    appendLE(UInt32(16), to: &out)
    appendLE(UInt16(1), to: &out)
    appendLE(UInt16(1), to: &out)
    appendLE(UInt32(sampleRate), to: &out)
    appendLE(UInt32(sampleRate * 2), to: &out)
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
