#if DEBUG && targetEnvironment(simulator)
  import notify
  import SwiftUI

  /// A test runner can reset only the simulated hosts it launched with its own channel.
  struct ReusableDemoRoot: ViewModifier {
    let model: AppModel
    @State private var generation = 0
    @State private var token: Int32?
    private let channel = UserDefaults.standard.string(forKey: "TamokDemoResetChannel")

    func body(content: Content) -> some View {
      if let channel, ProcessInfo.processInfo.arguments.contains("-TamokDemoResetChannel") {
        ZStack {
          content
            .onAppear {
              if generation > 0 {
                notify_post(channel + ".ready")
              }
            }
            .id(generation)
        }
        .onAppear { observe(channel) }
        .onDisappear {
          if let token {
            notify_cancel(token)
            self.token = nil
          }
        }
      } else {
        content
      }
    }

    private func observe(_ channel: String) {
      guard token == nil else { return }
      var registration: Int32 = 0
      let status = notify_register_dispatch(channel, &registration, .main) { _ in
        MainActor.assumeIsolated {
          guard model.isDemo, model.hosts.allSatisfy({ $0.demoProfile != nil }) else { return }
          InboxStorageKey.resetForUITestsIfAsked()
          model.startDemo()
          generation += 1
        }
      }
      if status == NOTIFY_STATUS_OK {
        token = registration
      }
    }
  }
#endif
