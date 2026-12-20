import SwiftUI
import TamokClient
import UserNotifications

/// Owns the entire preview: no real credentials, preferences, push registration or host connection.
final class DemoOnboardingSession {
  let model: AppModel
  let push: PushCoordinator
  let defaults: UserDefaults
  private let suiteName: String

  init?() {
    suiteName = "com.hardmax.tamok.onboarding-preview.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
    self.defaults = defaults
    push = PushCoordinator(center: DemoNotificationCenter(), defaults: defaults, registerForRemoteNotifications: {})
    model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(),
      defaults: defaults, pushKeys: nil, push: push
    )
    // Launch arguments such as -TamokDemo also reach a separate defaults suite during UI tests.
    // Keep this flow visible until its own Done, irrespective of the outer app's demo state.
    model.pairAnotherMachine()
  }

  func stop() {
    model.stopDemo()
    defaults.removePersistentDomain(forName: suiteName)
  }
}

private struct DemoNotificationCenter: NotificationAuthorizing {
  func authorizationStatus() async -> UNAuthorizationStatus {
    .authorized
  }

  func requestAuthorization() async throws -> Bool {
    true
  }
}

/// Settings presents this in a full-screen cover; the real AppModel is never passed into the flow.
struct DemoOnboarding: View {
  @Environment(\.dismiss) private var dismiss
  @State private var session = DemoOnboardingSession()

  var body: some View {
    Group {
      if let session {
        OnboardingView(start: .welcome, usesDemoHost: true, close: { dismiss() })
          .environment(session.model)
          .environment(session.push)
          .defaultAppStorage(session.defaults)
          .task { await session.push.refreshAuthorization() }
          .onChange(of: session.model.isOnboarding) { _, showing in
            if !showing {
              dismiss()
            }
          }
      } else {
        VStack {
          Text("Onboarding preview is unavailable.")
          Button("Close") { dismiss() }
        }
      }
    }
    .onDisappear { session?.stop() }
  }
}
