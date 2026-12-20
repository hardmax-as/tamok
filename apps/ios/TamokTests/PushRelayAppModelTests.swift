import Foundation
import Synchronization
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Answers the relay's calls without a network: 201 with fixed keys for a registration, 200 otherwise.
private final nonisolated class AppFakeRelay: PushRelayHTTP {
  static let created = #"{"handle":"dGFtb2stdGVzdC1oYW5kbA","ownerKey":"bES3krwJlDin1Kai0-Jvm7uUGtCYHmyZiki8hjNawjc","#
    + #""sendKey":"qF5YL4lGHWN1RbpKf2NJ83_j5JgdGphjhdGAHEdJrBs"}"#
  private let methods = Mutex<[String]>([])

  var calls: [String] {
    methods.withLock { $0 }
  }

  func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
    let method = request.httpMethod ?? ""
    methods.withLock { $0.append(method) }
    return method == "POST" ? (201, Data(Self.created.utf8)) : (200, Data(#"{"ok":true}"#.utf8))
  }
}

/// The app keeps each machine's push relay registration in that machine's Keychain record (TAM-147), gives the
/// machine only the handle and send key, and deletes the registration when the machine is removed.
@Suite(.timeLimit(.minutes(5)))
struct PushRelayAppModelTests {
  static let token = String(repeating: "ab", count: 32)
  static let route = PushRoute(mode: .relay, relay: PushRelayOrigin.production, registered: false)

  private func model(_ relay: AppFakeRelay, records: InMemoryHostRecordStore) throws -> (AppModel, String) {
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: records,
      defaults: UserDefaults(suiteName: "tamok-relay-\(UUID().uuidString)") ?? .standard,
      relayRegistrar: PushRelayRegistrar(client: PushRelayClient(http: relay))
    )
    try model.addPairing(
      endpoint: HostEndpoint(userInput: "mini.example.ts.net"),
      reply: PairResponse(deviceId: "dev", token: "t", hostName: "Mac mini")
    )
    return try (model, #require(model.records.first?.id))
  }

  @Test func aRelayMachineGetsOnlyTheHandleAndTheRecordKeepsTheRest() async throws {
    let relay = AppFakeRelay()
    let records = InMemoryHostRecordStore()
    let (model, hostId) = try model(relay, records: records)
    let forHost = await model.resolvePushRoute(
      hostId: hostId, route: Self.route, token: Self.token, environment: .production
    )
    #expect(forHost?.handle == "dGFtb2stdGVzdC1oYW5kbA")
    #expect(forHost?.sendKey == "qF5YL4lGHWN1RbpKf2NJ83_j5JgdGphjhdGAHEdJrBs")
    let saved = try #require(try records.loadAll().first?.pushRelay)
    #expect(saved.token == Self.token && saved.ownerKey == "bES3krwJlDin1Kai0-Jvm7uUGtCYHmyZiki8hjNawjc")
    #expect(relay.calls == ["POST"])

    // Pushing directly again: the phone deletes the registration at the relay and forgets it.
    let direct = await model.resolvePushRoute(
      hostId: hostId, route: .direct, token: Self.token, environment: .production
    )
    #expect(direct == nil)
    #expect(try records.loadAll().first?.pushRelay == nil)
    #expect(relay.calls == ["POST", "DELETE"])
  }

  @Test func removingTheMachineDeletesItsRelayRegistration() async throws {
    let relay = AppFakeRelay()
    let (model, hostId) = try model(relay, records: InMemoryHostRecordStore())
    _ = await model.resolvePushRoute(hostId: hostId, route: Self.route, token: Self.token, environment: .production)
    model.forget(hostId: hostId)
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while relay.calls != ["POST", "DELETE"], ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(relay.calls == ["POST", "DELETE"])
  }

  @Test func theRelaySettingExplainsWhatTheRelaySees() {
    var settings = HostSettings(
      hostName: "Mac mini", pushEnabled: true, pushDone: false, pushPreview: true, pushLimits: false,
      njunisEnabled: false, asOf: Date(), pushRelay: false, pushDirectAvailable: false
    )
    let withoutKey = HostNotificationToggles.relaySubtitle(settings)
    #expect(withoutKey.hasPrefix("This Mac has no Apple push key"))
    #expect(withoutKey.contains("end-to-end encrypted"))
    #expect(withoutKey.contains("IP address"))
    settings.pushDirectAvailable = true
    #expect(HostNotificationToggles.relaySubtitle(settings).hasPrefix("For a Mac without"))
    #expect(HostSettingsModel.title(for: HostSettingKey.pushRelay) == "Push relay")
  }
}
