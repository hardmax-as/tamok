import notify
import XCTest

/// Launch arguments that start the inbox from its default choices (TAM-22, TAM-43: status view, last active, nothing
/// pinned, collapsed or starred), so what another test left behind never changes what a test sees. The app removes
/// the stored choices at launch (`InboxStorageKey.resetForUITestsIfAsked`).
enum InboxLaunch {
  static let disablePush = ["-TamokDisablePushRegistration"]
  static let reset = disablePush + ["-TamokResetInboxViews", "YES"]
}

/// Only suites with identical demo arguments share a process. A new runner, or any intervening
/// launch with different arguments, starts a fresh demo before returning to the test.
@MainActor
enum ReusableDemo {
  private static var channel: String?

  static func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    let arguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    if !extra.isEmpty {
      channel = nil
      app.launchArguments = arguments + extra
      app.launch()
      return app
    }
    if app.state == .runningForeground, reset() {
      return app
    }
    let channel = "com.hardmax.tamok.uitest.demo." + UUID().uuidString
    self.channel = channel
    app.launchArguments = arguments + ["-TamokDemoResetChannel", channel]
    app.launch()
    return app
  }

  static func reset() -> Bool {
    guard let channel else { return false }
    var token: Int32 = 0
    guard notify_register_check(channel + ".ready", &token) == NOTIFY_STATUS_OK else { return false }
    defer { notify_cancel(token) }
    var changed: Int32 = 0
    // A new registration reports an initial change. Only accept the acknowledgement of this reset.
    notify_check(token, &changed)
    guard notify_post(channel) == NOTIFY_STATUS_OK else { return false }
    return ElementReadiness.wait(timeout: 5) {
      notify_check(token, &changed) == NOTIFY_STATUS_OK && changed != 0
    }
  }
}
