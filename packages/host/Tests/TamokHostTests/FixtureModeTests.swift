import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// `tamok-host serve --fixtures` for the XCUITest E2E (TAM-10): a reusable pairing code and `/fixtures/*`
/// controls that exist only in fixture mode, never otherwise.
@Suite(.timeLimit(.minutes(1)))
struct FixtureModeTests {
  static let code = "E2EFIXT9"

  // MARK: The guard

  @Test(arguments: [false, true]) func fixtureServeCannotEnableDirectOrRelayPush(relay: Bool) throws {
    var config = try HostConfig(dataDirectory: makeTempDirectory(), pushEnabled: true)
    config.pushRelay = relay
    TamokCommandLine.configureServePush(&config, fixtures: true, requested: true)
    #expect(!config.pushEnabled && !config.pushRelay)
  }

  @Test func fixturePairingCodeExistsOnlyWithFixtures() {
    let environment = ["TAMOK_FIXTURE_PAIRING_CODE": Self.code]
    #expect(TamokCommandLine.fixturePairingCode(fixtures: false, environment: environment) == nil)
    #expect(TamokCommandLine.fixturePairingCode(fixtures: false, environment: [:]) == nil)
    #expect(TamokCommandLine.fixturePairingCode(fixtures: true, environment: environment) == Self.code)
    let generated = TamokCommandLine.fixturePairingCode(fixtures: true, environment: [:])
    #expect(generated?.count == DeviceStore.codeLength)
    // A code too short to be one is replaced, not trusted.
    let short = TamokCommandLine.fixturePairingCode(fixtures: true, environment: ["TAMOK_FIXTURE_PAIRING_CODE": "AB"])
    #expect(short?.count == DeviceStore.codeLength)
    #expect(short != "AB")
  }

  @Test func aHostWithoutFixturesHasNoFixtureRoutesAndRejectsTheFixtureCode() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let bearer = ["Authorization": "Bearer \(Self.code)"]
    #expect(try await host.get("/fixtures/state", headers: bearer).1.statusCode == 404)
    #expect(try await host.post("/fixtures/reset", body: Data(), headers: bearer).1.statusCode == 404)
    #expect(try await host.post("/fixtures/restart", body: Data(), headers: bearer).1.statusCode == 404)
    let (_, pair) = try await host.post("/v1/pair", body: Self.pairBody())
    #expect(pair.statusCode == 401)
  }

  @Test func storeWithoutFixtureCodeRejectsIt() async throws {
    let store = try DeviceStore(directory: makeTempDirectory())
    await #expect(throws: DeviceStoreError.invalidCode) { try await store.pair(code: Self.code, deviceName: "x") }
  }

  // MARK: Fixture mode

  @Test func theFixtureCodePairsMoreThanOnce() async throws {
    let host = try await TestHost.start(fixtureCode: Self.code)
    defer { Task { await host.stop() } }
    for name in ["E2E one", "E2E two"] {
      let (data, response) = try await host.post("/v1/pair", body: Self.pairBody(name: name))
      #expect(response.statusCode == 200)
      let reply = try WireCoding.decoder().decode(PairResponse.self, from: data)
      #expect(await host.runtime.devices.authenticate(token: reply.token)?.name == name)
    }
    // One-time codes still work and still burn.
    let (code, _) = try await host.runtime.devices.createPairingCode()
    #expect(try await host.post("/v1/pair", body: Self.pairBody(code: code)).1.statusCode == 200)
    #expect(try await host.post("/v1/pair", body: Self.pairBody(code: code)).1.statusCode == 401)
  }

  @Test func fixtureRoutesNeedTheCodeAsBearerAndNoOrigin() async throws {
    let host = try await TestHost.start(fixtureCode: Self.code)
    defer { Task { await host.stop() } }
    #expect(try await host.get("/fixtures/state").1.statusCode == 401)
    #expect(try await host.get("/fixtures/state", headers: ["Authorization": "Bearer WRONGCODE"]).1.statusCode == 401)
    let fromPage = ["Authorization": "Bearer \(Self.code)", "Origin": "http://evil.example"]
    #expect(try await host.get("/fixtures/state", headers: fromPage).1.statusCode == 403)
    #expect(try await host.get("/fixtures/state", headers: Self.bearer).1.statusCode == 200)
  }

  @Test func stateReportsPtyInputAndAuditForAReply() async throws {
    let host = try await TestHost.start(fixtureCode: Self.code)
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    try await client.send(.sendText(requestId: "r1", sessionId: "fixture:docs", text: "Add an example"))
    let error = try await client.receive { $0.writeResult("r1") }
    #expect(error == nil)

    let state = try await host.fixtureState()
    #expect(state.instance == host.runtime.fixtures?.instance)
    let write = try #require(state.writes.first)
    #expect(state.writes.count == 1)
    #expect(write.sessionId == "fixture:docs")
    #expect(write.kind == "text")
    #expect(write.ptyInput == ["\u{1B}[200~Add an example\u{1B}[201~", "\r"])
    #expect(state.audit.map(\.result) == [AuditEntry.requested, "ok"], "the intent comes before the outcome")
    #expect(state.audit.allSatisfy { $0.kind == .sendText })
    #expect(state.audit.first?.sessionId == "fixture:docs")
    #expect(state.audit.first?.byteCount == "Add an example".utf8.count)
  }

  @Test func setStateChangesASessionAndResetRestoresTheWorld() async throws {
    let host = try await TestHost.start(fixtureCode: Self.code)
    defer { Task { await host.stop() } }
    let body = Data(#"{"sessionId":"fixture:docs","state":"failed","preview":"exit 2"}"#.utf8)
    #expect(try await host.post("/fixtures/sessions/state", body: body, headers: Self.bearer).1.statusCode == 200)
    try await eventually { await host.runtime.registry.session("fixture:docs")?.state == .failed }
    #expect(await host.runtime.registry.session("fixture:docs")?.preview == "exit 2")

    let unknown = Data(#"{"sessionId":"fixture:nope","state":"failed"}"#.utf8)
    #expect(try await host.post("/fixtures/sessions/state", body: unknown, headers: Self.bearer).1.statusCode == 404)
    let badState = Data(#"{"sessionId":"fixture:docs","state":"exploded"}"#.utf8)
    #expect(try await host.post("/fixtures/sessions/state", body: badState, headers: Self.bearer).1.statusCode == 400)

    try await host.fixture.send(text: "hi", sessionID: "auth")
    #expect(try await host.post("/fixtures/reset", body: Data(), headers: Self.bearer).1.statusCode == 200)
    try await eventually { await host.runtime.registry.session("fixture:docs")?.state == .idle }
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.registry.session("fixture:tests")?.pendingPermission?.id == "perm-1")
  }

  @Test func restartAnswersFirstThenCallsTheHook() async throws {
    let restarted = Flag()
    let host = try await TestHost.start(fixtureCode: Self.code, onRestart: { await restarted.set() })
    defer { Task { await host.stop() } }
    #expect(try await host.post("/fixtures/restart", body: Data(), headers: Self.bearer).1.statusCode == 200)
    try await eventually { await restarted.value }
  }

  /// TAM-19 in fixture mode: a session whose only prompt is a numbered dialog on its screen. The card comes
  /// from `ScreenDialog.parse`, and a choice reaches the fake agent as its digit alone.
  @Test func aScreenDialogSessionIsAnsweredWithTheDigit() async throws {
    let sources = await FixtureSource.demoSources(replyDelay: nil)
    let herdr = try #require(sources.first { $0.id == "fixture-herdr" })
    let pick = try #require(try await herdr.discover().first { $0.id == "pick" })
    let request = try #require(pick.pendingPermission)
    #expect(pick.state == .needsYou(reason: .question))
    #expect(pick.statusSource == .heuristic)
    #expect(request.tool == ScreenDialog.toolName)
    #expect(request.choices.count == 3)
    let screen = try #require(try await herdr.screen(sessionID: "pick"))
    #expect(screen.vt.contains("› 1. Yes, proceed (y)"))

    await #expect(throws: SourceError.notSupported) {
      try await herdr.answer(permissionID: request.id, decision: .allow, sessionID: "pick")
    }
    try await herdr.answer(permissionID: request.id, decision: .answer(request.choices[2]), sessionID: "pick")
    let last = try #require(await herdr.recordedInput.last)
    #expect(last.terminal == ["3"])
    let after = try #require(try await herdr.discover().first { $0.id == "pick" })
    #expect(after.pendingPermission == nil)
    #expect(after.state == .idle)
  }

  // MARK: Helpers

  static var bearer: [String: String] {
    ["Authorization": "Bearer \(code)"]
  }

  static func pairBody(code: String = Self.code, name: String = "E2E") throws -> Data {
    try WireCoding.wireEncoder().encode(PairRequest(code: code, deviceName: name))
  }
}

actor Flag {
  private(set) var value = false
  func set() {
    value = true
  }
}

extension TestHost {
  func fixtureState() async throws -> FixtureControl.StateReply {
    let (data, response) = try await get("/fixtures/state", headers: FixtureModeTests.bearer)
    guard response.statusCode == 200 else { throw TimeoutError() }
    return try WireCoding.decoder().decode(FixtureControl.StateReply.self, from: data)
  }
}
