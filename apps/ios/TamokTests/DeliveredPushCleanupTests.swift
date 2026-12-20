import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UserNotifications

/// Stands in for the delivered notifications in Notification Center.
final class FakeDeliveredNotifications: DeliveredNotificationsManaging {
  var delivered: [DeliveredPush]
  private(set) var removed: [String] = []

  init(_ delivered: [DeliveredPush]) {
    self.delivered = delivered
  }

  func deliveredAttentionPushes() async -> [DeliveredPush] {
    delivered
  }

  func removeDelivered(identifiers: [String]) {
    removed += identifiers
    delivered.removeAll { identifiers.contains($0.identifier) }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct DeliveredPushCleanupTests {
  let waiting = PushReference.forSession("zmx:waiting")
  let resolved = PushReference.forSession("zmx:resolved")

  func alert(_ title: String, reference: String, thread: String = "tamok") -> [AnyHashable: Any] {
    ["aps": ["alert": ["title": title, "body": "on studio"], "thread-id": thread], "tamok": ["session": reference]]
  }

  func make(_ delivered: [DeliveredPush], status: UNAuthorizationStatus = .authorized)
    -> (PushCoordinator, FakeDeliveredNotifications)
  {
    let fake = FakeDeliveredNotifications(delivered)
    let push = PushCoordinator(
      center: FakeNotificationCenter(status: status),
      deliveredNotifications: fake,
      defaults: UserDefaults(suiteName: "tamok-cleanup-tests-\(UUID().uuidString)") ?? .standard,
      registrationEnabled: false,
      registerForRemoteNotifications: {}
    )
    return (push, fake)
  }

  @Test func clearPushReferenceIsReadOnlyWhenWellFormed() {
    let clear: [AnyHashable: Any] = ["aps": ["content-available": 1], "tamok": ["clearSession": resolved]]
    #expect(DeliveredPushCleanup.clearReference(in: clear) == resolved)
    #expect(DeliveredPushCleanup.clearReference(in: ["tamok": ["clearSession": "zmx:resolved"]]) == nil)
    #expect(DeliveredPushCleanup.clearReference(in: alert("Claude needs you", reference: resolved)) == nil)
  }

  @Test func onlyNeedsYouAndFailedSessionAlertsAreCleanable() {
    #expect(DeliveredPushCleanup.attentionReference(in: alert("Claude needs you", reference: waiting)) == waiting)
    #expect(DeliveredPushCleanup.attentionReference(in: alert("Codex failed", reference: waiting)) == waiting)
    #expect(DeliveredPushCleanup.attentionReference(in: alert("Claude is done", reference: waiting)) == nil)
    #expect(DeliveredPushCleanup.attentionReference(in: alert("CI failed", reference: waiting, thread: "tamok-ci"))
      == nil)
  }

  @Test func clearPushRemovesOnlyThatSessionsAlerts() async {
    let (push, fake) = make([
      DeliveredPush(identifier: "one", reference: resolved),
      DeliveredPush(identifier: "two", reference: waiting),
    ])
    #expect(await push.clearDelivered(reference: resolved) == 1)
    #expect(fake.removed == ["one"])
    #expect(await push.clearDelivered(reference: "not-a-reference") == 0)
  }

  @Test func liveInboxReconcilesResolvedSessionsOnly() async {
    let sessions = [
      SessionSummary(
        id: "zmx:waiting", title: "a", agent: "claude", source: "zmx", cwd: nil,
        state: .needsYou(reason: .permission), statusSource: .hook, updatedAt: Date()
      ),
      SessionSummary(
        id: "zmx:resolved", title: "b", agent: "claude", source: "zmx", cwd: nil,
        state: .working, statusSource: .hook, updatedAt: Date()
      ),
    ]
    let references = DeliveredPushCleanup.resolvedReferences(sessions)
    #expect(references == [resolved])
    let (push, fake) = make([
      DeliveredPush(identifier: "one", reference: resolved),
      DeliveredPush(identifier: "two", reference: waiting),
    ])
    await push.refreshAuthorization()
    #expect(await push.reconcileDelivered(resolved: references) == 1)
    #expect(fake.removed == ["one"])

    // Without notification permission there is nothing delivered to read.
    let (denied, untouched) = make([DeliveredPush(identifier: "one", reference: resolved)], status: .denied)
    await denied.refreshAuthorization()
    #expect(await denied.reconcileDelivered(resolved: references) == 0)
    #expect(untouched.removed.isEmpty)
  }
}
