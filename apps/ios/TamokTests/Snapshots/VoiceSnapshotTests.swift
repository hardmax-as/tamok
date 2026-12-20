import SwiftUI
@testable import Tamok
import Testing

@Suite(.timeLimit(.minutes(5)))
struct VoiceSnapshotTests {
  @Test(arguments: [DynamicTypeSize.large, .accessibility5])
  func listening(size: DynamicTypeSize) async throws {
    let voice = VoiceModel(
      detail: ComposerSnapshotTests.model(.empty), audio: TestVoiceAudio(), language: .norwegian, readAloud: false
    )
    voice.foreground(true)
    voice.talk()
    defer { voice.leave() }
    for _ in 0 ..< 200 where voice.phase == .preparing {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(voice.phase == .listening)
    TamokSnapshot.assert(
      VoiceControls(voice: voice, close: {}), named: "listening-\(TamokSnapshot.name(size))",
      appearance: .light, size: size, width: 375, height: size.isAccessibilitySize ? 1500 : 800
    )
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, [DynamicTypeSize.large, .accessibility3])
  func voice(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    let model = VoiceModel(
      detail: ComposerSnapshotTests.model(.live), audio: TestVoiceAudio(), language: .norwegian, readAloud: true
    )
    TamokSnapshot.assert(
      VoiceControls(voice: model, close: {}),
      named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance, size: size, height: size == .large ? 800 : 1100
    )
  }
}
