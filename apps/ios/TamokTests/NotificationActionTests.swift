import TamokClient
import TamokProtocol
import Testing
import UserNotifications

extension NotificationServiceTests {
  @Test func everyNotificationActionRequiresUnlockAndApproveOpensTheApp() throws {
    let categories = PushNotificationCategories.all
    let actions = categories.flatMap(\.actions)
    #expect(Set(actions.map(\.identifier)) == Set([PushNotificationAction.approve, .deny, .reply].map(\.rawValue)))
    #expect(actions.allSatisfy { $0.options.contains(.authenticationRequired) })
    for action in actions where action.identifier == PushNotificationAction.approve.rawValue {
      #expect(action.options.contains(.foreground))
    }
    let reply = try #require(actions.first { $0.identifier == PushNotificationAction.reply.rawValue })
    #expect(reply is UNTextInputNotificationAction)
  }

  @Test func serviceAddsActionsOnlyForAnAuthenticatedOfferForThisSession() throws {
    let keys = try #require(KeychainPushPreviewKeyStore.fromBundle(.main))
    let key = PushPreviewKey.generate()
    try keys.save(key)
    defer { try? keys.deleteAll() }
    let now = Date()
    for session in ["zmx:a", "different"] {
      let row = SessionSummary(
        id: session,
        title: "",
        agent: "claude",
        source: "zmx",
        cwd: nil,
        state: .idle,
        statusSource: .hook,
        updatedAt: now,
        capabilities: [.answerPermission],
        pendingPermission: .init(
          id: "hook-a",
          kind: .toolUse,
          tool: "Edit",
          summary: "Edit",
          detail: "Full diff",
          evidenceComplete: true,
          askedAt: now
        )
      )
      let binding = try #require(PushActionBinding(row))
      let box = try #require(PushPreviewCrypto.seal(
        .init(title: "Generic", body: "Generic", action: binding),
        with: key
      ))
      let delivered = try #require(try deliver(request(preview: box)))
      #expect(delivered
        .categoryIdentifier == (session == "zmx:a" ? PushNotificationCategories.identifier(for: binding) : ""))
    }
  }
}
