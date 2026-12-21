import AVFAudio
import SwiftUI

struct VoiceView: View {
  let voice: VoiceModel
  @AppStorage private var readAloud: Bool
  @AppStorage("voiceLanguage") private var savedLanguage = ""
  @Environment(\.scenePhase) private var scenePhase
  let close: () -> Void

  init(voice: VoiceModel, sessionKey: String, close: @escaping () -> Void) {
    self.voice = voice
    _readAloud = AppStorage(wrappedValue: false, "voiceReadAloud." + sessionKey)
    self.close = close
  }

  static func model(detail: SessionDetailModel, sessionKey: String, locale: Locale) -> VoiceModel {
    let defaults = UserDefaults.standard
    let language = defaults.string(forKey: "voiceLanguage").flatMap(VoiceLanguage.init(rawValue:))
    return VoiceModel(
      detail: detail, audio: audio(), language: language ?? VoiceLanguage(locale: locale),
      readAloud: defaults.bool(forKey: "voiceReadAloud." + sessionKey),
      nowPlaying: SystemNowPlaying(), voiceStore: VoiceSelectionStore(defaults: defaults),
      autoSendSettings: VoiceAutoSendSettings.load(from: defaults)
    )
  }

  private static func audio() -> any VoiceAudio {
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("-TamokFixtureVoice") {
        return FixtureVoiceAudio()
      }
    #endif
    return DeviceVoiceAudio()
  }

  var body: some View {
    VoiceControls(voice: voice, close: {
      voice.leave()
      close()
    })
    .onChange(of: voice.detail.canCompose) {
      if !voice.detail.canCompose {
        voice.interrupt()
      }
    }
    .onChange(of: voice.language) { savedLanguage = voice.language.rawValue }
    .onChange(of: voice.readAloud) { readAloud = voice.readAloud }
    .onChange(of: voice.detail.store.transcripts[voice.detail.sessionId]) { voice.transcriptChanged() }
    .onChange(of: scenePhase, initial: true) { voice.foreground(
      scenePhase == .active,
      background: scenePhase == .background
    ) }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
      if let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
         type == AVAudioSession.InterruptionType.began.rawValue
      {
        voice.interrupt()
      }
    }
    .onDisappear { voice.leave() }
    .attachmentPreviews(voice.detail)
  }
}

struct VoiceControls: View {
  let voice: VoiceModel
  let close: () -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack {
          Text("Voice").font(.hanken(.title, weight: .bold)).accessibilityAddTraits(.isHeader)
          Spacer()
          Button("Done", action: close).accessibilityIdentifier("voice-close")
        }
        if let title = voice.detail.session?.title {
          Text(verbatim: title).font(.hanken(.headline)).foregroundStyle(Palette.inkSecondary)
        }
        VStack(spacing: 16) {
          Text(verbatim: voice.phase == .ready && !voice.detail.canCompose ? "Read-only session" : voice.phase.status)
            .font(.hanken(.largeTitle, weight: .bold))
            .accessibilityIdentifier("voice-status")
          Button(action: voice.talk) {
            Label(
              voice.phase == .listening ? "Finish" : "Talk",
              systemImage: voice.phase == .listening ? "stop.fill" : "mic.fill"
            )
            .font(.hanken(.title2, weight: .semibold))
            .foregroundStyle(Palette.onInk)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .disabled(!voice.detail.canCompose || voice.phase == .preparing || voice.phase == .finishing)
          .accessibilityIdentifier("voice-talk")
          if voice.phase == .speaking {
            Button("Stop reading", action: voice.interrupt).accessibilityIdentifier("voice-stop-reading")
          }
        }
        if let message = voice.message ?? voice.detail.errorMessage {
          Text(verbatim: message).accessibilityIdentifier("voice-error")
        }
        if !voice.detail.attachments.isEmpty {
          AttachmentChips(model: voice.detail, voice: voice)
        }
        if let upload = voice.detail.uploadStatus {
          Text(verbatim: upload)
        }
        TextField(
          "Draft",
          text: Binding(get: { voice.detail.draft }, set: { voice.detail.draft = $0 }),
          axis: .vertical
        )
        .lineLimit(1 ... 6)
        .textFieldStyle(.roundedBorder)
        .disabled(!voice.detail.canCompose || [.listening, .finishing].contains(voice.phase) || voice.detail.isSending)
        .accessibilityIdentifier("voice-draft")
        let canSend = voice.detail.canSend && ![.preparing, .listening, .finishing].contains(voice.phase)
        Button("Send", systemImage: "arrow.up") {
          voice.interrupt()
          Task { await voice.detail.send() }
        }
        .opacity(canSend ? 1 : 0.4)
        .disabled(!canSend)
        .accessibilityIdentifier("voice-send")
        Divider()
        Toggle("Read replies aloud", isOn: Binding(get: { voice.readAloud }, set: voice.setReadAloud))
          .accessibilityIdentifier("voice-read-aloud")
        Picker("Language", selection: Binding(get: { voice.language }, set: voice.select)) {
          ForEach(VoiceLanguage.allCases, id: \.self) { Text(verbatim: $0.name).tag($0) }
        }
        .pickerStyle(.menu)
      }
      .padding(20)
    }
    .background(Palette.page.ignoresSafeArea())
    .tint(Palette.ink)
    .foregroundStyle(Palette.ink)
  }
}

#if DEBUG
  /// Deterministic audio for the fixture-host UI test, including the review-before-Send step.
  private final class FixtureVoiceAudio: VoiceAudio {
    func authorize(_: VoiceLanguage) async throws {}
    func listen(_: VoiceLanguage) throws -> AsyncStream<VoiceRecognitionEvent> {
      AsyncStream { output in
        output.yield(.words("List the routes.", final: true))
        output.finish()
      }
    }

    func finishListening() {}
    func speak(_: String, language _: VoiceLanguage, finished _: @escaping () -> Void) {}
    func stop() {}
  }
#endif
