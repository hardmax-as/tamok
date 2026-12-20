import SwiftUI
import UIKit

/// Cancelable countdown strip inside the composer capsule before opt-in voice auto-send submits.
struct AutoSendCountdownBar: View {
  let voice: VoiceModel

  private var progress: Double {
    guard voice.countdownTotal > 0 else { return 0 }
    return Double(voice.countdownRemaining) / Double(voice.countdownTotal)
  }

  var body: some View {
    HStack(spacing: 8) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        voice.cancelCountdownKeepingDraft()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 32, height: 32)
          .background(Palette.card, in: .circle)
      }
      .buttonStyle(.plain)
      .frame(width: 40, height: 40)
      .accessibilityLabel("Cancel auto-send")
      .accessibilityHint("Stops the countdown and keeps the text in your draft")
      .accessibilityIdentifier("voice-countdown-cancel")

      HStack(spacing: 8) {
        ZStack {
          Circle()
            .stroke(Palette.inkTertiary.opacity(0.25), lineWidth: 2.5)
          Circle()
            .trim(from: 0, to: max(0, min(1, progress)))
            .stroke(Palette.working, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .animation(.linear(duration: 0.2), value: progress)
          Text(verbatim: "\(max(1, voice.countdownRemaining))")
            .font(.mono(.caption2, weight: .bold))
            .foregroundStyle(Palette.ink)
            .monospacedDigit()
        }
        .frame(width: 24, height: 24)

        Text(verbatim: "Sending in \(max(1, voice.countdownRemaining))s…")
          .font(.hanken(.footnote, weight: .medium))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("voice-countdown-label")

      Button {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        voice.sendCountdownNow()
      } label: {
        ComposerRoundGlyph(symbol: "arrow.up", fill: Palette.ink)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Send now")
      .accessibilityIdentifier("voice-countdown-send-now")
    }
    .padding(.horizontal, 4)
    .padding(.vertical, 2)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("voice-countdown-bar")
  }
}

/// Compact pill above the composer while per-session AirPods hands-free conversation mode is active.
struct HandsFreeStatusBanner: View {
  let voice: VoiceModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var statusLine: String {
    if let notice = voice.handsFreePermissionNotice {
      return notice
    }
    if voice.handsFreePaused {
      return "Hands-free paused"
    }
    switch voice.phase {
    case .listening: return "Hands-free · Listening"
    case .countdown: return "Hands-free · Sending in \(max(1, voice.countdownRemaining))s"
    case .waitingForReply: return "Hands-free · Waiting for reply"
    case .speaking: return "Hands-free · Reading reply"
    case .paused: return "Hands-free · Reply paused"
    case .preparing, .finishing: return "Hands-free · Preparing…"
    case .ready: return "Hands-free · Ready"
    }
  }

  private var iconName: String {
    if voice.handsFreePermissionNotice != nil {
      return "hand.raised.fill"
    }
    if voice.handsFreePaused {
      return "airpods.gen3"
    }
    return voice.phase == .listening ? "waveform" : "airpods.gen3"
  }

  private var tint: Color {
    if voice.handsFreePermissionNotice != nil {
      return Palette.needsYou
    }
    return voice.handsFreePaused ? Palette.inkSecondary : Palette.working
  }

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: iconName)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(tint)
        .symbolEffect(.variableColor.iterative, isActive: voice.phase == .listening && !reduceMotion)
        .accessibilityHidden(true)

      Text(verbatim: statusLine)
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)

      if voice.isReadingAloud, voice.handsFreePermissionNotice == nil {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          voice.bargeIn()
        } label: {
          Text("Talk")
            .font(.hanken(.caption, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(Palette.card, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Interrupt reply and talk")
        .accessibilityIdentifier("hands-free-barge-in")
      } else if voice.handsFreePaused, voice.handsFreePermissionNotice == nil {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          voice.resumeHandsFree()
        } label: {
          Text("Resume")
            .font(.hanken(.caption, weight: .semibold))
            .foregroundStyle(Palette.onInk)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(Palette.working, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Resume hands-free mode")
        .accessibilityIdentifier("hands-free-resume")
      } else if !voice.handsFreePaused {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          voice.pauseHandsFree()
        } label: {
          Image(systemName: "pause.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Palette.ink)
            .frame(width: 28, height: 28)
            .background(Palette.card, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pause hands-free mode")
        .accessibilityIdentifier("hands-free-pause")
      }

      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        voice.setHandsFreeMode(false)
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 28, height: 28)
          .background(Palette.card, in: .circle)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("End hands-free mode")
      .accessibilityIdentifier("hands-free-end")
    }
    .padding(.leading, 12)
    .padding(.trailing, 6)
    .padding(.vertical, 6)
    .controlGlass(.capsule, rim: Palette.controlBorder)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("hands-free-banner")
  }
}

/// Compact dismissible banner shown when the auto-send safety gate holds a phrase in draft for review.
struct VoiceAutoSendNoticeBanner: View {
  let message: String
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "shield.lefthalf.filled")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Palette.needsYou)
        .accessibilityHidden(true)
      Text(verbatim: message)
        .font(.hanken(.caption))
        .foregroundStyle(Palette.ink)
        .lineLimit(2)
      Spacer(minLength: 4)
      Button(action: dismiss) {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 24, height: 24)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Dismiss voice notice")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .controlGlass(.rect(cornerRadius: 16), rim: Palette.controlBorder)
    .accessibilityIdentifier("voice-autosend-notice")
  }
}
