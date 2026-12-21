import SwiftUI
import TamokClient

@main
struct TamokApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @Environment(\.scenePhase) private var scenePhase
  @State private var didEnterBackground = false
  /// Settings → Appearance, per device (`AppAppearance`).
  @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue

  init() {
    CrashReporting.startIfEnabled()
    Typography.configureAppearance()
    InboxStorageKey.resetForUITestsIfAsked()
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("-TamokResetChatPreviews") {
        UserDefaults.standard.removeObject(forKey: "showPreviewsInChat")
      }
      if ProcessInfo.processInfo.arguments.contains("-TamokResetStartSettings") {
        StartPreferences().forgetLaunchSettings()
      }
    #endif
  }

  var body: some Scene {
    WindowGroup {
      RootView()
      #if DEBUG && targetEnvironment(simulator)
        .modifier(ReusableDemoRoot(model: delegate.model))
      #endif
        // One scroll edge for every screen and sheet (TAM-170).
        .softScrollEdges()
        .environment(delegate.model)
        .environment(delegate.push)
        .font(.hanken(.body))
        .tint(Palette.ink)
        .preferredColorScheme(Self.testAppearance ?? AppAppearance.resolve(appearance).colorScheme)
    }
    .onChange(of: scenePhase) { _, phase in
      // In the background the host is told nothing is on screen, so pushes reach the lock screen.
      delegate.push.setActive(phase == .active)
      if phase == .background {
        didEnterBackground = true
      } else if phase == .active {
        let fromBackground = didEnterBackground
        didEnterBackground = false
        Task {
          await delegate.model.sceneBecameActive(fromBackground: fromBackground)
          await delegate.push.refreshAuthorization()
        }
        Task { await delegate.model.updates.checkIfDue(isDemo: delegate.model.isDemo) }
      }
    }
  }

  /// The app follows Settings → Appearance (System by default). UI tests only: `-TamokAppearance dark|light`
  /// pins one over it, because
  /// neither `XCUIDevice.shared.appearance` nor `-AppleInterfaceStyle` switched it reliably
  /// (docs/versions/2026-11-27-xcuitest-dark-appearance.md).
  private static var testAppearance: ColorScheme? {
    #if DEBUG
      switch UserDefaults.standard.string(forKey: "TamokAppearance") {
      case "dark": .dark
      case "light": .light
      default: nil
      }
    #else
      nil
    #endif
  }
}

struct RootView: View {
  @Environment(AppModel.self) private var model
  @Environment(PushCoordinator.self) private var push
  @AppStorage(InboxStorageKey.pinned) private var pinned = ""

  private var focusPairings: [String: String] {
    Dictionary(uniqueKeysWithValues: model.records.compactMap { record in
      record.pushKeyId.map { (record.id, $0) }
    })
  }

  private func updateFocus() {
    PinnedSessionFocusFilter.update(pins: StoredSet.decode(pinned), pairings: focusPairings, defaults: model.defaults)
  }

  var body: some View {
    Group {
      if model.isOnboarding {
        OnboardingView(start: model.onboardingStart)
          .environment(\.hostClient, model.onboardingHost?.client)
      } else {
        switch model.phase {
        case .welcome:
          OnboardingView(start: .welcome)
        case .connected:
          // A fresh inbox (and navigation) when the demo starts or stops: nothing from one set of machines stays.
          InboxView()
            .id(model.isDemo)
        }
      }
    }
    .sheet(item: Bindable(push).actionReview) { route in
      NotificationReviewView(route: route)
    }
    .alert("Notification action unavailable", isPresented: Binding(
      get: { push.actionError != nil }, set: {
        if !$0 {
          push.actionError = nil
        }
      }
    )) { Button("OK") { push.actionError = nil } } message: { Text(verbatim: push.actionError ?? "") }
    .onChange(of: pinned, initial: true) { updateFocus() }
    .onChange(of: focusPairings) { updateFocus() }
    .modifier(InboxSurfacePublisher())
    .sheet(isPresented: Binding(get: { showsExplanation }, set: { _ in })) {
      NotificationExplanationView(
        hostName: model.hostName,
        allow: { Task { await push.requestAuthorization() } },
        notNow: { push.dismissExplanation() }
      )
      .font(.hanken(.body))
      .tint(Palette.ink)
    }
    .featureAnnouncements(
      model.announcements,
      ready: model.phase == .connected && !model.isOnboarding && !showsExplanation
    )
  }

  /// Only after pairing, never in demo mode, and only while the system has not asked yet.
  private var showsExplanation: Bool {
    #if DEBUG
      // UI tests: `-TamokShowPushExplanation YES` shows it in demo mode for a screenshot.
      if UserDefaults.standard.bool(forKey: "TamokShowPushExplanation"), !push.explanationDismissed {
        return true
      }
    #endif
    // The onboarding asks for notifications itself (TAM-50).
    return model.phase == .connected && !model.isOnboarding
      && push.shouldExplain(isPaired: model.isPaired, isDemo: model.isDemo)
  }
}

extension EnvironmentValues {
  /// Commands go through this client (docs/STACK.md); tests and previews inject a fake.
  @Entry var hostClient: (any HostClient)?
}
