import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

extension PushPreviewPayloadTests {
  private struct LockedKeys: DevicePreviewKeys {
    func read(device _: String) throws -> Data? {
      throw DeviceStoreError.previewKeyUnavailable
    }

    func insertIfAbsent(_: Data, device _: String) throws {
      throw DeviceStoreError.previewKeyUnavailable
    }

    func remove(device _: String) throws {
      throw DeviceStoreError.previewKeyUnavailable
    }
  }

  @Test func lockedKeyStoreKeepsTheCommittedCriterionForBothTransports() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = DeviceStore(directory: directory, previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    let device = try await store.pair(code: code, deviceName: "Phone")
    let key = try #require(device.pushKey)
    let ref = PushReference.forSession("zmx:supa-123")
    let focus = PushReference.focus(pairingKeyID: key.id, sessionReference: ref)
    let locked = DeviceStore(directory: directory, previewKeys: LockedKeys())
    let apns = FakePushTransport(), relay = FakeRelay()
    let sender = PushSender(
      devices: locked,
      client: PushFixtures.client(apns, clock: TestClock()),
      relay: RelayFixtures.sender(relay)
    )
    for preview in [nil, Self.content] {
      let message = try Self.message(preview: preview)
      try await store.setPushToken(PushFixtures.token, environment: .sandbox, deviceId: device.deviceId)
      _ = await sender.send(message, toDevice: device.deviceId)
      let direct = try #require(apns.requests.last?.body)
      let aps = try #require(Self.json(direct)["aps"] as? [String: Any])
      #expect(aps["filter-criteria"] as? String == focus)
      #expect(try Self.envelope(direct) == nil)
      try await store.setPushRelay(RelayFixtures.registration(), deviceId: device.deviceId)
      _ = await sender.send(message, toDevice: device.deviceId)
      let body = try Self.json(#require(relay.calls.last).body)
      #expect(body["focus"] as? String == focus && body["preview"] == nil)
    }
    #expect(apns.requests.count == 2 && relay.calls.count == 2)
  }
}
