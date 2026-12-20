import SwiftUI
import UIKit

/// Inline live dictation strip inside the Liquid Glass composer capsule: immediate recording, live audio waveform,
/// language pill (NO/EN), Cancel (discards dictated words), and Confirm (keeps text in draft for review/Send).
struct InlineDictationBar: View {
  let voice: VoiceModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 8) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        voice.cancelDictation()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 32, height: 32)
          .background(Palette.card, in: .circle)
      }
      .buttonStyle(.plain)
      .frame(width: 40, height: 40)
      .accessibilityLabel("Cancel dictation")
      .accessibilityIdentifier("dictation-cancel")

      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        voice.toggleLanguage()
      } label: {
        Text(verbatim: voice.language.shortCode)
          .font(.mono(.caption2, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(Palette.card, in: .capsule)
      }
      .buttonStyle(.plain)
      .disabled(voice.phase == .finishing)
      .accessibilityLabel("Dictation language: \(voice.language.name)")
      .accessibilityHint("Switch between Norwegian Bokmål and English")
      .accessibilityIdentifier("dictation-language")

      Group {
        if voice.phase == .preparing {
          HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Starting mic…")
              .font(.hanken(.caption, weight: .medium))
              .foregroundStyle(Palette.inkSecondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } else if voice.phase == .finishing {
          HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Finishing…")
              .font(.hanken(.caption, weight: .medium))
              .foregroundStyle(Palette.inkSecondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          HStack(spacing: 8) {
            LiveWaveformView(levels: voice.levels, reduceMotion: reduceMotion)
              .frame(maxWidth: .infinity)
              .frame(height: 24)
            Text(verbatim: voice.elapsedLabel)
              .font(.mono(.caption2, weight: .medium))
              .foregroundStyle(Palette.inkSecondary)
              .monospacedDigit()
          }
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(voice.phase.status)
      .accessibilityValue(voice.phase == .listening ? voice.elapsedLabel : "")

      Button {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        voice.confirmDictation()
      } label: {
        if canQuickSend {
          Image(systemName: voice.phase == .finishing && !voice.sendImmediatelyOnFinish ? "ellipsis" : "checkmark")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Palette.ink)
            .frame(width: 32, height: 32)
            .background(Palette.card, in: .circle)
            .frame(width: 40, height: 40)
            .contentShape(.rect)
        } else {
          ComposerRoundGlyph(
            symbol: voice.phase == .finishing ? "ellipsis" : "checkmark",
            fill: Palette.working
          )
        }
      }
      .buttonStyle(.plain)
      .disabled(voice.phase == .finishing)
      .accessibilityLabel("Done dictating")
      .accessibilityHint("Stops recording and keeps the text in your draft")
      .accessibilityIdentifier("dictation-confirm")

      if canQuickSend {
        Button {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          voice.confirmAndSendDictation()
        } label: {
          ComposerRoundGlyph(
            symbol: voice.phase == .finishing && voice.sendImmediatelyOnFinish ? "ellipsis" : "arrow.up",
            fill: Palette.ink
          )
        }
        .buttonStyle(.plain)
        .disabled(voice.phase == .finishing)
        .accessibilityLabel("Stop and send")
        .accessibilityHint("Stops recording and sends the dictated message immediately")
        .accessibilityIdentifier("dictation-send")
      }
    }
    .padding(.horizontal, 4)
    .padding(.vertical, 2)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("inline-dictation-bar")
  }

  private var canQuickSend: Bool {
    !voice.detail.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && voice.detail.canSend
      && voice.detail.session?.pendingPermission == nil
  }
}

/// Real-time 22-bar audio-level waveform; swaps to a calm static level meter when Reduce Motion is enabled.
private struct LiveWaveformView: View {
  let levels: [Float]
  let reduceMotion: Bool

  var body: some View {
    if reduceMotion {
      GeometryReader { proxy in
        let peak = CGFloat(levels.last ?? 0.08)
        ZStack(alignment: .leading) {
          Capsule().fill(Palette.inkTertiary.opacity(0.28))
          Capsule()
            .fill(Palette.working)
            .frame(width: max(8, proxy.size.width * peak))
        }
        .frame(height: 6)
        .frame(maxHeight: .infinity)
      }
    } else {
      HStack(alignment: .center, spacing: 3) {
        ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
          Capsule()
            .fill(Palette.working.opacity(0.45 + Double(level) * 0.55))
            .frame(maxWidth: .infinity)
            .frame(height: max(4, CGFloat(level) * 24))
            .animation(.easeOut(duration: 0.08), value: level)
        }
      }
    }
  }
}

/// Inline dismissible notice when speech recognition or a spoken voice is unavailable.
struct VoiceErrorBanner: View {
  let message: String
  let dismiss: () -> Void
  @Environment(\.openURL) private var openURL

  private var mentionsSettings: Bool {
    message.localizedCaseInsensitiveContains("Settings")
  }

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "mic.slash.fill")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Palette.failed)
        .accessibilityHidden(true)
      Text(verbatim: message)
        .font(.hanken(.caption))
        .foregroundStyle(Palette.ink)
        .lineLimit(2)
      Spacer(minLength: 4)
      if mentionsSettings, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
        Button("Settings") {
          openURL(settingsURL)
        }
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(Palette.working)
        .buttonStyle(.plain)
      }
      Button(action: dismiss) {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 24, height: 24)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Dismiss voice error")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .controlGlass(.rect(cornerRadius: 16), rim: Palette.controlBorder)
    .accessibilityIdentifier("voice-error-banner")
  }
}
