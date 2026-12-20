#if DEBUG
  import Foundation

  /// UI tests trigger the demo host drop only after observing the live connection.
  enum DemoHostDropTrigger {
    static let name = "com.hardmax.tamok.uitest.drop-demo-host"
    private static var handler: (() -> Void)?

    static func observe(_ drop: @escaping () -> Void) {
      let first = handler == nil
      handler = drop
      guard first else { return }
      let token = UnsafeRawPointer(bitPattern: 0x7A6D6C)
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        token,
        { _, _, _, _, _ in
          Task { @MainActor in DemoHostDropTrigger.handler?() }
        },
        name as CFString,
        nil,
        .deliverImmediately
      )
    }
  }
#endif
