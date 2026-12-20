#if os(iOS)
  import TamokProtocol
  import UserNotifications

  public nonisolated enum PushNotificationCategories {
    public static func identifier(for binding: PushActionBinding) -> String {
      switch binding.subject {
      case .permission(_, _, .tool): "tamok.permission"
      case .permission(_, _, .question): "tamok.question"
      case .permission(_, _, .reviewQuestion): "tamok.reviewQuestion"
      case .permission(_, _, .reviewOnly): "tamok.inspect"
      case .message: "tamok.message"
      }
    }

    public static var all: Set<UNNotificationCategory> {
      let approve = UNNotificationAction(
        identifier: PushNotificationAction.approve.rawValue,
        title: "Approve",
        options: [.authenticationRequired, .foreground]
      )
      let inspect = UNNotificationAction(
        identifier: PushNotificationAction.approve.rawValue,
        title: "Review",
        options: [.authenticationRequired, .foreground]
      )
      let deny = UNNotificationAction(
        identifier: PushNotificationAction.deny.rawValue,
        title: "Deny",
        options: [.authenticationRequired, .destructive]
      )
      let reply = UNTextInputNotificationAction(
        identifier: PushNotificationAction.reply.rawValue,
        title: "Reply",
        options: [.authenticationRequired],
        textInputButtonTitle: "Send",
        textInputPlaceholder: "Reply"
      )
      func category(_ id: String, _ actions: [UNNotificationAction]) -> UNNotificationCategory {
        UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: [])
      }
      return [
        category("tamok.permission", [approve, deny]),
        category("tamok.question", [reply, deny, inspect]),
        category("tamok.reviewQuestion", [inspect, deny]),
        category("tamok.inspect", [inspect]),
        category(
          "tamok.message",
          [reply]
        ),
      ]
    }
  }
#endif
