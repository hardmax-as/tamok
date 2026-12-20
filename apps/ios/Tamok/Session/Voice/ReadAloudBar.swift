import SwiftUI

/// The Read Aloud player above the composer: which reply is playing ("Reply 3 of 5" and its first words), Previous,
/// Play/Pause, Next, the reading speed and Stop. The Lock Screen, Control Center and AirPods drive the same player.
struct ReadAloudBanner: View {
  let voice: VoiceModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: voice.phase == .paused ? "speaker.slash.fill" : "speaker.wave.2.fill")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Palette.working)
        .symbolEffect(.variableColor.iterative, isActive: voice.phase == .speaking && !reduceMotion)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: heading)
          .font(.hanken(.caption, weight: .semibold))
          .foregroundStyle(Palette.ink)
        if let snippet = voice.speakingSnippet {
          Text(verbatim: snippet)
            .font(.hanken(.caption2))
            .foregroundStyle(Palette.inkSecondary)
        }
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("read-aloud-now-playing")

      control("backward.fill", label: "Previous reply", id: "voice-previous", action: voice.playPrevious)
      control(
        voice.phase == .paused ? "play.fill" : "pause.fill",
        label: voice.phase == .paused ? "Resume reading" : "Pause reading",
        id: "voice-pause-resume", action: voice.togglePauseSpeaking
      )
      control("forward.fill", label: "Next reply", id: "voice-next", action: voice.playNext)

      Button(action: voice.cycleSpeechRate) {
        Text(verbatim: voice.speechRate.label)
          .font(.mono(.caption2, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .padding(.horizontal, 7)
          .frame(minWidth: 36, minHeight: 28)
          .background(Palette.card, in: .capsule)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Reading speed \(voice.speechRate.label)")
      .accessibilityHint("Applies from the next reply")
      .accessibilityIdentifier("voice-speed")

      control("xmark", label: "Stop reading", id: "voice-stop-reading", secondary: true, action: voice.interrupt)
    }
    .padding(.leading, 12)
    .padding(.trailing, 6)
    .padding(.vertical, 6)
    .controlGlass(.capsule, rim: Palette.controlBorder)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("read-aloud-banner")
  }

  private var heading: String {
    let state = voice.phase == .paused ? "Paused" : "Reading"
    guard let position = voice.playbackPosition else { return state }
    return "\(state) · \(position.index) of \(position.count)"
  }

  private func control(
    _ symbol: String, label: String, id: String, secondary: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: secondary ? 11 : 12, weight: .bold))
        .foregroundStyle(secondary ? Palette.inkSecondary : Palette.ink)
        .frame(width: 28, height: 28)
        .background(Palette.card, in: .circle)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityIdentifier(id)
  }
}
