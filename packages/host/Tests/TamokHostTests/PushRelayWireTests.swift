import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

// Relay mode (TAM-147) in the host's config, its settings and over the real WebSocket, with a fake relay
// (PushRelayHostTests.swift).

@Suite(.timeLimit(.minutes(5)))
struct PushRelayConfigTests {
  @Test func relayModeIsOffUntilTheUserOptsIn() throws {
    let directory = try makeTempDirectory()
    let environment = ["TAMOK_DATA_DIR": directory.path]
    let defaults = try HostConfig.load(environment: environment)
    #expect(!defaults.pushRelay)
    #expect(defaults.pushRelayOrigin == PushRelayOrigin.production)
    #expect(try HostConfig.load(environment: environment.merging(["TAMOK_PUSH_RELAY": "1"]) { $1 }).pushRelay)

    let file = directory.appending(path: "config.json")
    try Data(#"{"pushRelay": true, "pushRelayURL": "https://tamok-push-preview.hardmax.no/"}"#.utf8).write(to: file)
    let preview = try HostConfig.load(environment: environment)
    #expect(preview.pushRelay)
    #expect(preview.pushRelayOrigin == PushRelayOrigin.preview)

    try Data(#"{"pushRelay": true, "pushRelayURL": "http://evil.example/collect"}"#.utf8).write(to: file)
    #expect(try HostConfig.load(environment: environment).pushRelayOrigin == PushRelayOrigin.production)
  }

  @Test func thePhoneCanTurnRelayModeOnAndItWaitsForARestart() async throws {
    let config = try HostConfig(dataDirectory: makeTempDirectory(), hostName: "mac")
    let store = DeviceStore(directory: config.dataDirectory, previewKeys: FixturePreviewKeys())
    var environment = try HostSettingsService.Environment(home: makeTempDirectory(), executablePath: "/x/tamok-host")
    environment.apnsKeysPresent = { false }
    let service = HostSettingsService(
      config: config,
      environment: environment,
      registry: SessionRegistry(broker: PermissionBroker(timeout: .seconds(1))),
      devices: store,
      hostStatus: HostStatusSource(hostName: "mac", power: { nil })
    )
    let before = await service.snapshot(deviceId: "d")
    #expect(before.pushRelay == false)
    #expect(before.pushDirectAvailable == false)
    try await service.update([SettingChange(key: HostSettingKey.pushRelay, value: .bool(true))])
    let after = await service.snapshot(deviceId: "d")
    #expect(after.pushRelay == true)
    #expect(after.restartPending.contains(HostSettingKey.pushRelay))
    let saved = try HostConfig.load(environment: ["TAMOK_DATA_DIR": config.dataDirectory.path])
    #expect(saved.pushRelay)
  }
}

/// Over the real WebSocket.
@Suite(.timeLimit(.minutes(5)))
struct PushRelayOverTheWireTests {
  @Test func relayModeAnnouncesTheRouteBeforeAnySessionFrame() async throws {
    let relay = FakeRelay()
    let host = try await TestHost.start(pushRelay: RelayFixtures.sender(relay))
    let paired = try await host.pairDevice()
    let client = host.connect(token: paired.token)
    try await client.hello(deviceId: paired.deviceId)
    let first = try await client.receive()
    #expect(first == .pushRoute(PushRoute(mode: .relay, relay: RelayFixtures.origin, registered: false)))

    try await client.send(.registerPushRelay(RelayFixtures.registration()))
    let key = try await client.receive { frame -> PushPreviewKey? in
      if case let .pushKey(key) = frame {
        return key
      }
      return nil
    }
    #expect(key == paired.pushKey)
    #expect(await host.runtime.devices.list().first?.pushRelay == RelayFixtures.registration())
    client.close()

    let again = host.connect(token: paired.token)
    try await again.hello(deviceId: paired.deviceId)
    let route = try await again.receive()
    #expect(route == .pushRoute(PushRoute(mode: .relay, relay: RelayFixtures.origin, registered: true)))
    again.close()
    await host.stop()
  }

  @Test func relayModeDropsADirectTokenAndRefusesAnotherRelay() async throws {
    let host = try await TestHost.start(pushRelay: RelayFixtures.sender(FakeRelay()))
    let paired = try await host.pairDevice()
    let client = host.connect(token: paired.token)
    try await client.hello(deviceId: paired.deviceId)
    try await client.send(.registerPushToken(token: PushFixtures.token, environment: .production))
    try await client.send(.registerPushRelay(RelayFixtures.registration(relay: PushRelayOrigin.preview)))
    let refusal = try await client.receive { frame -> WireError? in
      if case let .error(error) = frame {
        return error
      }
      return nil
    }
    #expect(refusal.message.contains("different push relay"))
    let record = await host.runtime.devices.list().first
    #expect(record?.pushToken == nil)
    #expect(record?.pushRelay == nil)
    client.close()
    await host.stop()
  }

  @Test func directModeSendsNoRouteAndRefusesARelayRegistration() async throws {
    let host = try await TestHost.start()
    let paired = try await host.pairDevice()
    let client = host.connect(token: paired.token)
    try await client.hello(deviceId: paired.deviceId)
    let first = try await client.receive()
    if case .pushRoute = first {
      Issue.record("direct mode must not announce a route")
    }
    try await client.send(.registerPushRelay(RelayFixtures.registration()))
    let refusal = try await client.receive { frame -> WireError? in
      if case let .error(error) = frame {
        return error
      }
      return nil
    }
    #expect(refusal.message.contains("directly"))
    client.close()
    await host.stop()
  }

  @Test func revokingADeviceDeletesItsRelayRegistration() async throws {
    let relay = FakeRelay()
    let host = try await TestHost.start(pushRelay: RelayFixtures.sender(relay))
    let paired = try await host.pairDevice()
    try await host.runtime.devices.setPushRelay(RelayFixtures.registration(), deviceId: paired.deviceId)
    let settings = try #require(host.runtime.settings)
    #expect(try await settings.revoke(deviceId: paired.deviceId))
    let call = try #require(relay.calls.last)
    #expect(call.method == "DELETE")
    #expect(call.path == "/v1/registrations/\(RelayFixtures.registration().handle)")
    await host.stop()
  }
}
