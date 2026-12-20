import TamokClient
import TamokProtocol
import UIKit
import UserNotifications

/// Owns the app's state and receives what only an app delegate gets: the APNs device token and the
/// notification center's callbacks. The notification delegate is set before launch finishes, so a tap
/// that cold-launches the app is not lost.
final class AppDelegate: NSObject, UIApplicationDelegate {
  let push = PushCoordinator()
  private(set) lazy var model = AppModel(push: push)

  func application(
    _: UIApplication,
    didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().setNotificationCategories(PushNotificationCategories.all)
    UNUserNotificationCenter.current().delegate = self
    #if DEBUG
      // UI tests: `-TamokSimulatedPushSession <PushReference>` acts as if that push was tapped.
      if let reference = UserDefaults.standard.string(forKey: "TamokSimulatedPushSession") {
        push.didOpen(reference: reference)
      }
      // E2E against `tamok-host serve --fixtures` (TamokUITests/FixtureHostE2EUITests, scripts/e2e):
      // `-TamokE2EHost http://127.0.0.1:<port> -TamokE2EPairingCode <code>` pairs through the normal
      // pairing path at launch, replacing every earlier pairing.
      if let host = UserDefaults.standard.string(forKey: "TamokE2EHost"),
         let code = UserDefaults.standard.string(forKey: "TamokE2EPairingCode")
      {
        let model = model
        model.unpair(showOnboarding: false)
        Task { await model.pair(hostInput: host, code: code) }
      }
    #endif
    #if DEBUG && targetEnvironment(simulator)
      // `scripts/sim-push … preview`: installs the PUBLIC simulator test key, so an encrypted preview sealed
      // with it shows in the Simulator. Never in a device or Release build.
      if UserDefaults.standard.bool(forKey: "TamokInstallSimulatorPushKey") {
        try? KeychainPushPreviewKeyStore.fromBundle()?.save(.simulatorTest)
      }
    #endif
    return true
  }

  func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    push.didRegister(deviceToken: deviceToken)
  }

  func application(_: UIApplication, didFailToRegisterForRemoteNotificationsWithError _: any Error) {
    push.didFailToRegister()
  }

  /// A silent background push from a host (`tamok.clearSession`): the session it alerted about no longer needs
  /// the user, so its delivered "needs you" / "failed" alert leaves the Lock Screen and Notification Center.
  /// Anything else is ignored. `UIApplicationDelegate` is main-actor isolated, so this runs on the main actor.
  func application(
    _: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any]
  ) async -> UIBackgroundFetchResult {
    guard let reference = DeliveredPushCleanup.clearReference(in: userInfo) else { return .noData }
    return await push.clearDelivered(reference: reference) > 0 ? .newData : .noData
  }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
  // The notification center calls these off the main thread (the protocol is not main-actor isolated in
  // the iOS 27.2 SDK), so they are nonisolated and only the Sendable session reference crosses to the
  // main actor. Only the Sendable push target crosses.
  //
  // The completion-handler forms on purpose: with the `async` forms, Swift calls UIKit's completion
  // handler from a cooperative-pool thread, and UIKit asserts that the `didReceive` handler runs on the
  // main thread. That killed the app on every push tap (TestFlight 2611272143, SIGABRT in
  // `@objc closure #1 in AppDelegate.userNotificationCenter(_:didReceive:)`). Both handlers are now
  // called on the main actor.

  nonisolated func userNotificationCenter(
    _: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let content = notification.request.content
    let target = PushPayloadReader.target(in: content.userInfo, displayedFocus: content.filterCriteria)
    let handler = MainThreadHandler(completionHandler)
    Task { @MainActor in
      handler.call(push.presentationOptions(target: target))
    }
  }

  nonisolated func userNotificationCenter(
    _: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let opened = response.actionIdentifier == UNNotificationDefaultActionIdentifier
    let content = response.notification.request.content
    let info = content.userInfo
    let target = PushPayloadReader.target(in: info, displayedFocus: content.filterCriteria)
    let action = PushNotificationAction(rawValue: response.actionIdentifier)
    let input = (response as? UNTextInputNotificationResponse)?.userText
    let signed = action.flatMap { _ in
      KeychainPushPreviewKeyStore.fromBundle().flatMap { AuthenticatedPushAction(userInfo: info, key: $0.key(id:)) }
    }
    let handler = MainThreadHandler(completionHandler)
    Task { @MainActor in
      if let action, let signed {
        await push.perform(action, notification: signed, text: input, model: model)
      } else if opened {
        push.didOpen(target: target)
      }
      handler.call(())
    }
  }
}

// swiftlint:disable no_unchecked_sendable
/// Carries a UIKit completion handler (not marked Sendable in the SDK) to the main actor, where it is
/// called exactly once. Reviewed exception to the unchecked-Sendable ban (docs/STACK.md): the closure
/// is only ever invoked on the main actor (`call` is `@MainActor`), which is what UIKit requires.
private nonisolated struct MainThreadHandler<Value>: @unchecked Sendable {
  private let body: (Value) -> Void

  init(_ body: @escaping (Value) -> Void) {
    self.body = body
  }

  @MainActor func call(_ value: Value) {
    body(value)
  }
}

// swiftlint:enable no_unchecked_sendable
