import SwiftUI
import UIKit

/// Settings → Notifications: whether iOS allows them, a way to fix it, and a test notification.
struct NotificationSettingsSection: View {
  let push: PushCoordinator
  /// A live connection to a real host (the demo host sends no notifications).
  let canTest: Bool
  /// The machine that sends the test notification (TAM-55); nil: any live one.
  var testHostId: String?
  @Environment(\.openURL) private var openURL

  var body: some View {
    Section {
      LabeledContent("Status") {
        Text(Self.status(push.authorization))
      }
      .accessibilityIdentifier("settings-push-status")
      switch push.authorization {
      case .notDetermined:
        Button("Turn on notifications") {
          Task { await push.requestAuthorization() }
        }
        .accessibilityIdentifier("settings-push-enable")
      case .denied:
        Button("Open Settings") {
          if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            openURL(url)
          }
        }
        .accessibilityIdentifier("settings-push-open-settings")
      case .allowed:
        Button {
          Task { await push.sendTestNotification(hostId: testHostId) }
        } label: {
          HStack {
            Text("Send test notification")
            Spacer()
            if push.isSendingTest {
              ProgressView()
            }
          }
        }
        .disabled(!canTest || push.isSendingTest)
        .accessibilityIdentifier("settings-push-test")
        if let result = push.testResult {
          Text(verbatim: result)
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.inkSecondary)
            .accessibilityIdentifier("settings-push-test-result")
        }
      case .unknown:
        EmptyView()
      }
    } header: {
      Text("Notifications")
    } footer: {
      Text(Self.footer(push))
    }
    .listRowBackground(Palette.card)
  }

  static func status(_ authorization: PushCoordinator.Authorization) -> String {
    switch authorization {
    case .unknown: "Checking…"
    case .notDetermined: "Not turned on"
    case .denied: "Off in iOS Settings"
    case .allowed: "Allowed"
    }
  }

  static func footer(_ push: PushCoordinator) -> String {
    if push.registrationFailed {
      return "iOS could not register this phone for notifications. Check the network and reopen Tamok."
    }
    return "A notification says only which agent and which machine. Each machine's own screen above turns its "
      + "notifications on or off."
  }
}
