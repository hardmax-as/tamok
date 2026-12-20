import SwiftUI

/// Opt-in voice preferences in iPhone Settings. Auto-send defaults to OFF and never approves permissions.
struct VoiceSettingsSection: View {
  @AppStorage(VoiceAutoSendSettings.autoSendKey) private var autoSend = false
  @AppStorage(VoiceAutoSendSettings.countdownSecondsKey) private var countdownSeconds = 3
  @AppStorage(VoiceAutoSendSettings.silenceSecondsKey) private var silenceSeconds = 1.8
  @AppStorage(VoiceAutoSendSettings.highQualityAirPodsKey) private var highQualityAirPods = false

  var body: some View {
    Section {
      Toggle("Auto-send after dictation", isOn: $autoSend)
        .accessibilityIdentifier("settings-voice-auto-send")

      Picker("Send countdown", selection: $countdownSeconds) {
        ForEach(VoiceAutoSendSettings.countdownChoices, id: \.self) { seconds in
          Text("\(seconds)s").tag(seconds)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("settings-voice-countdown")

      Picker("Pause before sending", selection: $silenceSeconds) {
        Text("1.2s").tag(1.2)
        Text("1.8s").tag(1.8)
        Text("2.5s").tag(2.5)
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("settings-voice-silence")

      Toggle("High-quality AirPods recording", isOn: $highQualityAirPods)
        .accessibilityIdentifier("settings-voice-airpods-hq")
    } header: {
      Text("Voice & AirPods")
    } footer: {
      Text(
        "Off by default: dictation stays in your draft until you tap Send. When enabled (or during per-session "
          + "Hands-free mode), Tamok waits through a cancelable countdown and holds short (< 3 words), shell, or "
          + "destructive phrases for review. Tool approvals always require an on-screen tap."
      )
    }
    .listRowBackground(Palette.card)
  }
}
