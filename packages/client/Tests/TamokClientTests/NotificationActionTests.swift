import Foundation
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct NotificationActionTests {
  private func row(_ kind: PermissionRequest.Kind = .toolUse) -> SessionSummary {
    let time = Date(timeIntervalSince1970: 848_551_123.287)
    return SessionSummary(
      id: "zmx:one",
      title: "Session",
      agent: "claude",
      source: "zmx",
      cwd: nil,
      state: .needsYou(reason: .permission),
      statusSource: .hook,
      updatedAt: time,
      capabilities: [.answerPermission],
      pendingPermission: PermissionRequest(
        id: "hook-one",
        kind: kind,
        tool: kind == .toolUse ? "Bash" : "AskUserQuestion",
        summary: "Request",
        detail: "Complete operation",
        evidenceComplete: true,
        askedAt: time
      )
    )
  }

  @Test func approveAlwaysOpensTheOriginalFullReview() throws {
    for paged in [false, true] {
      var session = row()
      if paged {
        session.pendingPermission?.evidenceComplete = false
        session.pendingPermission?.pages = ApprovalEvidence(Data(String(repeating: "a", count: 50000).utf8))
      }
      let binding = try #require(PushActionBinding(session))
      let delivered = try WireCoding.decoder().decode(
        SessionSummary.self,
        from: WireCoding.wireEncoder().encode(session)
      )
      let permission = try #require(delivered.pendingPermission)
      #expect(PushNotificationAction.approve.effect(binding: binding, row: delivered, text: nil) == .review(permission))
      #expect(PushNotificationAction.deny.effect(binding: binding, row: delivered, text: nil) ==
        binding.answerID.map { .answer($0, .deny(message: nil)) })
    }
  }

  @Test func aReplacedRequestOrChangedEvidenceCannotReceiveAnyAction() throws {
    var session = row(.question)
    let binding = try #require(PushActionBinding(session))
    let answer = try #require(binding.answerID)
    #expect(PushNotificationAction.reply.effect(binding: binding, row: session, text: "My answer") ==
      .answer(answer, .answer("My answer")))
    #expect(PushNotificationAction.reply.effect(binding: binding, row: session, text: "  ") == nil)
    for changeID in [true, false] {
      session = row(.question)
      if changeID {
        session.pendingPermission?.id = "hook-two"
      } else {
        session.pendingPermission?.detail += " changed"
      }
      for action: PushNotificationAction in [.approve, .deny, .reply] {
        #expect(action.effect(binding: binding, row: session, text: "My answer") == nil)
      }
    }
    session.pendingPermission = nil
    #expect(PushNotificationAction.deny.effect(binding: binding, row: session, text: nil) == nil)
  }

  @Test func aScreenOrPagedQuestionCannotReceiveABlindTextAnswer() throws {
    var session = row(.question)
    session.pendingPermission?.evidenceComplete = false
    var binding = try #require(PushActionBinding(session))
    #expect(PushNotificationAction.reply.effect(binding: binding, row: session, text: "yes") == nil)
    #expect(PushNotificationAction.deny.effect(binding: binding, row: session, text: nil) != nil)
    session.pendingPermission?.id = "screen-appearance"
    session.pendingPermission?.tool = "Screen"
    binding = try #require(PushActionBinding(session))
    #expect(PushNotificationAction.deny.effect(binding: binding, row: session, text: nil) == nil)
    #expect(PushNotificationAction.reply.effect(binding: binding, row: session, text: "No") == nil)
    #expect(PushNotificationAction.approve.effect(binding: binding, row: session, text: nil) != nil)
  }

  @Test func aMessageReplyRequiresTheSameUnspentOrdinaryInputTurn() throws {
    var session = row()
    session.pendingPermission = nil
    session.state = .idle
    session.capabilities = [.sendText]
    let revision = UUID()
    session.broadcastRevision = revision
    let binding = try #require(PushActionBinding(session))
    let reply = PushNotificationAction.reply
    #expect(reply.effect(binding: binding, row: session, text: "Please explain") == .message(
      revision,
      "Please explain"
    ))
    #expect(reply.effect(binding: binding, row: session, text: "yes") == nil)
    session.broadcastRevision = UUID()
    #expect(reply.effect(binding: binding, row: session, text: "Please explain") == nil)
    session = row(.question)
    #expect(reply.effect(binding: binding, row: session, text: "Please explain") == nil)
  }

  @Test func onlyTheSealingHostCanReceiveAnAction() throws {
    let session = row()
    let key = PushPreviewKey.generate()
    let binding = try #require(PushActionBinding(session))
    let encrypted = try #require(PushPreviewCrypto.seal(.init(title: "Generic", body: "", action: binding), with: key))
    var box = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(encrypted)) as? [String: Any])
    func parse(_ reference: String) -> AuthenticatedPushAction? {
      AuthenticatedPushAction(userInfo: ["tamok": ["preview": box, "session": reference]], key: { _ in key })
    }
    let signed = try #require(parse(binding.session))
    let owner = PushRoutingHost(id: "owner", names: [], pushKeyId: key.id, sessionIds: [session.id])
    let other = PushRoutingHost(id: "other", names: [], pushKeyId: nil, sessionIds: [session.id])
    #expect(signed.resolve(in: [other]) == nil && signed.resolve(in: [owner, owner]) == nil)
    #expect(signed.resolve(in: [other, owner]) == HostSessionKey(hostId: owner.id, sessionId: session.id))
    #expect(parse(PushReference.forSession("other")) == nil)
    box["box"] = String(encrypted.box.reversed())
    #expect(parse(binding.session) == nil)
  }
}
