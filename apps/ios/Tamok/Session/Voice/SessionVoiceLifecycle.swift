import AVFAudio
import SwiftUI

/// Keeps `VoiceModel` alive across the entire `SessionDetailView` lifecycle so "Read replies aloud" keeps working
/// inside Chat, handles audio interruptions/route changes safely, and restores composer focus after third-party
/// keyboard (Wispr Flow / Superwhisper) app-switch handoffs.
struct SessionVoiceLifecycleModifier: ViewModifier {
  let detail: SessionDetailModel
  let sessionKey: String
  @Binding var voice: VoiceModel?
  @Environment(\.locale) private var locale
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage("voiceLanguage") private var savedLanguage = ""
  @AppStorage(VoiceAutoSendSettings.autoSendKey) private var autoSend = false
  @AppStorage(VoiceAutoSendSettings.countdownSecondsKey) private var countdownSeconds = 3
  @AppStorage(VoiceAutoSendSettings.silenceSecondsKey) private var silenceSeconds = 1.8
  @AppStorage(VoiceAutoSendSettings.highQualityAirPodsKey) private var highQualityAirPods = false
  @State private var wasFocusedBeforeBackground = false

  func body(content: Content) -> some View {
    content
      .onAppear {
        ensureVoice()
      }
      .sheet(isPresented: Binding(
        get: { voice?.showsVoicePicker == true },
        set: { voice?.showsVoicePicker = $0 }
      )) {
        if let voice {
          VoicePickerSheet(voice: voice)
        }
      }
      .onChange(of: detail.canCompose) {
        if !detail.canCompose {
          voice?.handleSessionStateChanged()
          voice?.cancelDictation()
        }
      }
      .onChange(of: detail.session?.pendingPermission?.id) {
        voice?.handleSessionStateChanged()
      }
      .onChange(of: detail.session?.state) {
        voice?.handleSessionStateChanged()
      }
      .onChange(of: currentAutoSendSettings) { _, updated in
        voice?.autoSendSettings = updated
      }
      .onChange(of: voice?.language) { _, new in
        if let new {
          savedLanguage = new.rawValue
        }
      }
      .onChange(of: voice?.readAloud) { _, new in
        if let new {
          UserDefaults.standard.set(new, forKey: "voiceReadAloud." + sessionKey)
        }
      }
      .onChange(of: detail.store.transcripts[detail.sessionId]) {
        voice?.transcriptChanged()
      }
      .onChange(of: scenePhase, initial: true) { oldPhase, newPhase in
        handleScenePhase(old: oldPhase, new: newPhase)
      }
      .modifier(VoiceAudioNotificationsModifier(voice: voice))
  }

  private func handleScenePhase(old oldPhase: ScenePhase, new newPhase: ScenePhase) {
    if newPhase == .active {
      ensureVoice()
      voice?.foreground(true)
      if oldPhase != .active, wasFocusedBeforeBackground, detail.canCompose, detail.mode != .changes {
        wasFocusedBeforeBackground = false
        detail.composerFocused = true
      }
    } else {
      if oldPhase == .active {
        wasFocusedBeforeBackground = detail.composerFocused
      }
      voice?.foreground(false, background: newPhase == .background)
    }
  }

  private var currentAutoSendSettings: VoiceAutoSendSettings {
    VoiceAutoSendSettings(
      autoSendAfterDictation: autoSend,
      countdownSeconds: countdownSeconds,
      silenceEndpointSeconds: silenceSeconds,
      preferHighQualityAirPods: highQualityAirPods
    )
  }

  private func ensureVoice() {
    guard voice == nil else { return }
    let created = VoiceView.model(detail: detail, sessionKey: sessionKey, locale: locale)
    created.autoSendSettings = currentAutoSendSettings
    created.foreground(scenePhase == .active)
    voice = created
  }
}

private struct VoiceAudioNotificationsModifier: ViewModifier {
  let voice: VoiceModel?

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
        if let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
           type == AVAudioSession.InterruptionType.began.rawValue
        {
          voice?.handleAudioInterruption()
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
        if let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
           reasonValue == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        {
          voice?.handleHeadphonesDisconnected()
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: AVAudioApplication.inputMuteStateChangeNotification)
      ) { note in
        if let muted = note.userInfo?[AVAudioApplication.muteStateKey] as? Bool {
          voice?.handleInputMuteChanged(muted)
        }
      }
  }
}

extension View {
  func sessionVoiceLifecycle(
    detail: SessionDetailModel,
    sessionKey: String,
    voice: Binding<VoiceModel?>
  ) -> some View {
    modifier(SessionVoiceLifecycleModifier(detail: detail, sessionKey: sessionKey, voice: voice))
  }
}
