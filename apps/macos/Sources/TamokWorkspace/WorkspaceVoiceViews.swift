import AppKit
import SwiftUI

/// Settings → Voice tab: completely opt-in (default OFF) so macOS Dictation, Wispr Flow, Superwhisper, and
/// Claude Code `/voice` stay untouched unless the user explicitly enables Tamok's built-in on-device voice.
struct WorkspaceVoiceSettingsView: View {
  @Bindable var settings: WorkspaceVoiceSettings

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        enableSection
        Divider()
        inputSection
        Divider()
        sendingSection
        Divider()
        readAloudSection
        Divider()
        safetySection
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(20)
    }
  }

  private var enableSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Built-in Voice (Opt-in)").font(.headline)
      Toggle("Enable built-in voice dictation & Read Aloud", isOn: $settings.enabled)
        .accessibilityIdentifier("workspace.settings.voice.enabled")
      Text(
        "Off by default so macOS Dictation, Wispr Flow, Superwhisper, and Claude Code /voice work without "
          + "interference. When off, Tamok never opens the microphone or registers voice shortcuts."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var inputSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Input & AirPods").font(.headline)
      Picker("Dictation language", selection: $settings.language) {
        ForEach(WorkspaceVoiceLanguage.allCases) { lang in
          Text(verbatim: lang.name).tag(lang)
        }
      }
      .accessibilityIdentifier("workspace.settings.voice.language")

      Picker("In-window shortcut", selection: $settings.shortcut) {
        ForEach(WorkspaceVoiceShortcut.allCases) { preset in
          Text(verbatim: preset.title).tag(preset)
        }
      }
      .accessibilityIdentifier("workspace.settings.voice.shortcut")

      Text(
        "Global hotkeys are never claimed. Fn / Fn+Space (Wispr Flow), ⌥Space (Superwhisper), "
          + "Left ⌥ (Nordic symbols), Space, and Esc stay reserved."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)

      Toggle("Prefer built-in Mac microphone while AirPods play", isOn: $settings.preferBuiltInMic)
        .accessibilityIdentifier("workspace.settings.voice.preferBuiltInMic")
      Text(
        "Pins speech capture to your Mac's built-in mic when available so AirPods stay in full stereo A2DP "
          + "quality instead of dropping to hands-free call audio."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
    .disabled(!settings.enabled)
  }

  private var sendingSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Sending").font(.headline)
      Toggle("Auto-send after dictation pause", isOn: $settings.autoSend)
        .accessibilityIdentifier("workspace.settings.voice.autoSend")
      Text(
        "Off by default: dictated text is inserted into the focused terminal via bracketed paste without pressing "
          + "Return. When enabled, silence triggers a cancelable countdown where any key cancels."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)

      HStack(spacing: 16) {
        Picker("Countdown", selection: $settings.countdownSeconds) {
          ForEach(WorkspaceVoiceSettings.countdownChoices, id: \.self) { secs in
            Text("\(secs)s").tag(secs)
          }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 190)

        Picker("Pause", selection: $settings.silenceSeconds) {
          Text("1.2s").tag(1.2)
          Text("1.8s").tag(1.8)
          Text("2.5s").tag(2.5)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 190)
      }
    }
    .disabled(!settings.enabled)
  }

  private var readAloudSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Read Aloud").font(.headline)
      Toggle("Read focused agent replies aloud", isOn: $settings.readAloud)
        .accessibilityIdentifier("workspace.settings.voice.readAloud")
      Picker("Reading speed", selection: $settings.speechRate) {
        ForEach(WorkspaceVoiceSpeechRate.allCases) { rate in
          Text(verbatim: rate.label).tag(rate)
        }
      }
      .pickerStyle(.segmented)
      .frame(maxWidth: 220)
      Text("Uses output-only speech synthesis with AVAudioRoutingArbiter so AirPods stay in stereo A2DP.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .disabled(!settings.enabled)
  }

  private var safetySection: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label("Always-on voice safety firewall", systemImage: "shield.lefthalf.filled")
        .font(.subheadline.weight(.semibold))
      Text(
        "Voice never approves permission prompts, never auto-submits into plain shells or working/unknown tabs, "
          + "and holds short (< 3 words) or destructive commands for manual Return."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// Floating compact pill over the reader area while Workspace voice dictation, countdown, or Read Aloud is active.
struct WorkspaceVoiceOverlayPill: View {
  let voice: WorkspaceVoiceController

  var body: some View {
    if voice.settings.enabled, voice.isActiveOverlayVisible {
      VStack(spacing: 6) {
        if let err = voice.errorMessage ?? voice.notice {
          HStack(spacing: 8) {
            Image(systemName: voice.errorMessage != nil ? "mic.slash.fill" : "shield.lefthalf.filled")
              .foregroundStyle(voice.errorMessage != nil ? Color.red : Color.orange)
            Text(verbatim: err)
              .font(.caption)
              .lineLimit(2)
            Button { voice.dismissBanners() } label: {
              Image(systemName: "xmark").font(.caption2.weight(.bold))
            }
            .buttonStyle(.plain)
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .background(.regularMaterial, in: Capsule())
        }

        if voice.phase != .idle || voice.handsFreeTabKey != nil {
          activeBar
        }
      }
      .padding(.bottom, 12)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("workspace.voice.overlay")
    }
  }

  private var activeBar: some View {
    HStack(spacing: 10) {
      Image(systemName: symbolName)
        .foregroundStyle(voice.phase == .countdown ? Color.orange : Color.accentColor)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: statusHeading)
          .font(.caption.weight(.semibold))
        if !voice.draft.isEmpty {
          Text(verbatim: voice.draft)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.head)
        }
      }
      .frame(maxWidth: 320, alignment: .leading)

      if voice.phase == .listening {
        Button("Insert") { voice.stopAndInsert() }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("workspace.voice.insert")
        Button("Send") { voice.stopAndSend() }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .accessibilityIdentifier("workspace.voice.send")
      } else if voice.phase == .countdown {
        Button("Cancel") { voice.cancelCountdown() }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("workspace.voice.cancelCountdown")
        Button("Send now") { voice.sendCountdownNow() }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .accessibilityIdentifier("workspace.voice.sendNow")
      } else if voice.phase == .speaking {
        Button("Stop") { voice.stopSpeaking() }
          .buttonStyle(.bordered)
          .controlSize(.small)
      }

      Button { voice.cancel() } label: {
        Image(systemName: "xmark.circle.fill")
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .help("Cancel voice session (Esc)")
      .accessibilityIdentifier("workspace.voice.close")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .background(.ultraThinMaterial, in: Capsule())
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
    .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
  }

  private var symbolName: String {
    switch voice.phase {
    case .listening: "waveform"
    case .countdown: "timer"
    case .speaking: "speaker.wave.2.fill"
    case .waitingForReply: "airpods.gen3"
    default: "mic.fill"
    }
  }

  private var statusHeading: String {
    if voice.phase == .countdown {
      return "Sending in \(max(1, voice.countdownRemaining))s — any key cancels"
    }
    if voice.handsFreeTabKey != nil {
      return "Hands-free · \(voice.phase.label)"
    }
    return "\(voice.phase.label) · \(voice.settings.language.shortCode)"
  }
}

/// Optional status-bar pill shown ONLY when **Settings → Voice → Enable built-in voice** is ON.
struct WorkspaceVoiceStatusPill: View {
  let voice: WorkspaceVoiceController
  @State private var showsPopover = false

  var body: some View {
    if voice.settings.enabled {
      Button {
        if voice.isDictating || voice.phase == .countdown {
          voice.toggleDictation()
        } else {
          showsPopover.toggle()
        }
      } label: {
        HStack(spacing: 4) {
          Image(systemName: voice.isDictating ? "waveform" : (voice.handsFreeTabKey != nil ? "airpods.gen3" : "mic"))
            .foregroundStyle(voice.isDictating || voice.handsFreeTabKey != nil ? Color.accentColor : Color.secondary)
          Text(verbatim: voice.settings.language.shortCode)
            .font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .help("Built-in Voice (opt-in)")
      .accessibilityIdentifier("statusBar.voice")
      .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 8) {
          Button(voice.isDictating ? "Stop & Insert" : "Start Dictation") {
            showsPopover = false
            voice.toggleDictation()
          }
          Button(voice.isHandsFreeForFocusedTab ? "End Hands-Free (This Tab)" : "Start Hands-Free (This Tab)") {
            showsPopover = false
            voice.toggleHandsFreeForFocusedTab()
          }
          Button(voice.phase == .speaking ? "Stop Reading" : "Read Latest Reply") {
            showsPopover = false
            if voice.phase == .speaking {
              voice.stopSpeaking()
            } else {
              voice.readLatestReply()
            }
          }
          Divider()
          Button("Switch to \(voice.settings.language.toggled.name)") {
            voice.settings.language = voice.settings.language.toggled
          }
        }
        .padding(12)
        .frame(minWidth: 210)
      }
    }
  }
}
