#if DEBUG
  import Foundation

  /// UI tests only (TAM-52): the test tells the app when to route its simulated push, so the test waits on state
  /// ("session A is on screen") instead of racing a timer. The UI test runner posts the Darwin notification
  /// `name`; both processes run in the same Simulator, so it arrives. Never compiled into Release builds.
  enum SimulatedPushTrigger {
    static let name = "com.hardmax.tamok.uitest.deliver-simulated-push"
    private static var handler: (() -> Void)?

    /// Calls `deliver` on the main actor each time the test posts `name`. One observer for the app's lifetime;
    /// a later call replaces the handler.
    static func observe(_ deliver: @escaping () -> Void) {
      let first = handler == nil
      handler = deliver
      guard first else { return }
      // The Darwin center needs a non-NULL observer token; nothing is ever removed.
      let token = UnsafeRawPointer(bitPattern: 0x7A6D6B)
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        token,
        { _, _, _, _, _ in
          Task { @MainActor in SimulatedPushTrigger.handler?() }
        },
        name as CFString,
        nil,
        .deliverImmediately
      )
    }
  }
#endif
