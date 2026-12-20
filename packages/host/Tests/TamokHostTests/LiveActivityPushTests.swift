import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LiveActivityPushTests {
  @Test func countsUseOnlyTheActivityTokenAndPrivatePayloadShape() async throws {
    let transport = FakePushTransport()
    let client = PushFixtures.client(transport, clock: TestClock())
    let (devices, id) = try await PushFixtures.store()
    let token = PushFixtures.otherToken
    try await devices.setActivityToken(PushFixtures.token, environment: .sandbox, active: true, deviceID: id)
    try await devices.setActivityToken(token, environment: .sandbox, active: true, deviceID: id)
    try await devices.setActivityToken(PushFixtures.token, environment: .sandbox, active: false, deviceID: id)
    let notifier = PushNotifier(
      hostName: "Private Mac",
      sender: PushSender(devices: devices, client: client),
      log: { _ in }
    )
    await notifier.handle(.snapshot(seq: 1, sessions: [
      PushFixtures.session("private-one", .working), PushFixtures.session("private-two", .needsYou(reason: .input)),
    ]))
    try await eventually { !transport.requests.isEmpty }
    let push = try #require(transport.requests.first)
    #expect(push.url.lastPathComponent == token)
    #expect(push.headers["apns-topic"] == "com.hardmax.tamok.push-type.liveactivity")
    #expect(push.headers["apns-push-type"] == "liveactivity")
    let json = try #require(JSONSerialization.jsonObject(with: push.body) as? [String: Any])
    let aps = try #require(json["aps"] as? [String: Any])
    #expect(Set(json.keys) == ["aps"])
    #expect(Set(aps.keys) == ["timestamp", "stale-date", "event", "content-state"])
    #expect(aps["event"] as? String == "update")
    #expect(aps["content-state"] as? [String: Int] == ["working": 1, "needsYou": 1])
    #expect(push.headers["apns-priority"] == "5")
    await notifier.handle(.sessionRemoved(seq: 2, id: "private-one"))
    try await eventually { transport.requests.count == 2 }
    let next = try #require(transport.requests.last)
    let payload = try #require(JSONSerialization.jsonObject(with: next.body) as? [String: Any])
    let updated = try #require(payload["aps"] as? [String: Any])
    #expect(updated["content-state"] as? [String: Int] == ["working": 0, "needsYou": 1])
    _ = try await devices.revoke(id: id)
    #expect(await devices.activityTargets().isEmpty)
    await notifier.stop()
  }
}
