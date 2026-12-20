import TamokClient
import UserNotifications

/// Replaces the generic alert ("Claude needs you", "on <host>") with the real title and body the host
/// sealed for this phone (TAM-30). The key comes from the Keychain group the app shares with this
/// extension. If anything is missing or does not decrypt, the notification is delivered exactly as it
/// arrived. Nothing is logged: the decrypted text is session data.
///
/// Runs synchronously (one Keychain read and one ChaChaPoly open), so the content handler is called
/// before `didReceive` returns and the system never has to fall back on `serviceExtensionTimeWillExpire`.
///
/// Also compiled into TamokTests (`NotificationServiceTests`), whose default isolation is the main actor,
/// hence the explicit `nonisolated`: the system calls the extension off the main thread.
final nonisolated class NotificationService: UNNotificationServiceExtension {
  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    guard let keys = KeychainPushPreviewKeyStore.fromBundle(),
          let preview = PushPreviewDecoder.content(in: request.content.userInfo, key: keys.key(id:)),
          let content = request.content.mutableCopy() as? UNMutableNotificationContent
    else {
      contentHandler(request.content)
      return
    }
    if let action = preview.action, action.session == PushPayloadReader.sessionReference(in: content.userInfo) {
      content.categoryIdentifier = PushNotificationCategories.identifier(for: action)
    } else {
      content.categoryIdentifier = ""
    }
    content.title = preview.title
    content.body = preview.body
    if let mark = Self.mark(forDecryptedTitle: preview.title), let url = mark.imageURL,
       let attachment = try? UNNotificationAttachment(identifier: mark.imageName, url: url)
    {
      content.attachments.append(attachment)
    }
    contentHandler(content)
  }

  /// The encrypted v1 preview carries the host's fixed alert heading, followed by an optional project.
  /// Usage alerts, test pushes and older generic "Agent" headings have no local identity.
  private static func mark(forDecryptedTitle title: String) -> AgentIdentity.Mark? {
    let heading = title.components(separatedBy: " · ").first ?? title
    for suffix in [" needs you", " failed", " is done"] where heading.hasSuffix(suffix) {
      let identity = AgentIdentity(program: String(heading.dropLast(suffix.count)))
      return identity.mark == .other ? nil : identity.mark
    }
    return nil
  }
}
