import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// End-to-end tests of the permission hook endpoints and of auth: a real server on a random port.
@Suite(.timeLimit(.minutes(1)))
struct HostHookAndAuthTests {
  // MARK: Permission hook

  @Test func permissionHookIsAnsweredFromThePhone() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.addIdentifiedSession("abc123")
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    let body = try hookFixture("permission-request-bash")
    let request = try #require(HookForwarder.request(
      agent: "claude", arguments: [
        "PermissionRequest",
        "--socket",
        HookSocket.address(directory: host.runtime.config.dataDirectory).path,
      ],
      stdin: body, environment: ["ZMX_SESSION": "auth"]
    ))
    let hookCall = Task { await HookForwarder.forward(request) }
    let session = try await client.receive { frame in
      frame.updatedSession.flatMap { $0.id == "fixture:auth" && $0.pendingPermission != nil ? $0 : nil }
    }
    let permission = try #require(session.pendingPermission)
    #expect(session.state == .needsYou(reason: .permission))
    #expect(permission.detail.hasPrefix("rm -rf node_modules\n\nWorking directory: "))

    try await client.send(.answerPermission(
      requestId: "p1",
      sessionId: session.id,
      permissionId: permission.id,
      decision: .allow
    ))
    let error = try await client.receive { $0.writeResult("p1") }
    #expect(error == .some(nil))

    let decision = try await JSONDecoder().decode(JSONValue.self, from: hookCall.value)
    #expect(decision["hookSpecificOutput"]?["hookEventName"] == .string("PermissionRequest"))
    #expect(decision["hookSpecificOutput"]?["decision"]?["behavior"] == .string("allow"))
    // The fixture source itself was not asked: the hook carried the answer.
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [.answerPermission])
  }

  @Test func permissionHookTimesOutWithAnEmptyBody() async throws {
    let host = try await TestHost.start(hookTimeout: .milliseconds(300))
    defer { Task { await host.stop() } }
    let start = ContinuousClock.now
    let (data, response) = try await host.post(
      "/hooks/claude/permission-request",
      body: hookFixture("permission-request-bash")
    )
    #expect(response.statusCode == 200)
    #expect(data.isEmpty)
    #expect(ContinuousClock.now - start < .seconds(5))
    // The prompt is still open at the Mac.
    let session = try #require(await host.runtime.registry.session("hook:abc123"))
    #expect(session.state == .needsYou(reason: .permission))
    #expect(session.pendingPermission == nil)
  }

  @Test func permissionHookAnswersAtOnceWhenNoPhoneCanAnswer() async throws {
    let host = try await TestHost.start(hookTimeout: .seconds(30), holdWhenUnreachable: false)
    defer { Task { await host.stop() } }
    let start = ContinuousClock.now
    let (data, response) = try await host.post(
      "/hooks/claude/permission-request",
      body: hookFixture("permission-request-bash")
    )
    #expect(response.statusCode == 200)
    #expect(data.isEmpty)
    #expect(ContinuousClock.now - start < .seconds(2))
    let session = try #require(await host.runtime.registry.session("hook:abc123"))
    #expect(session.state == .needsYou(reason: .permission))
  }

  @Test func eventHookClearsAPromptAnsweredAtTheMac() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let hookCall = Task { try await host.post(
      "/hooks/claude/permission-request",
      body: hookFixture("permission-request-bash")
    ) }
    try await eventually { await !host.runtime.broker.held.isEmpty }

    let (_, eventResponse) = try await host.post("/hooks/claude/event", body: hookFixture("post-tool-use"))
    #expect(eventResponse.statusCode == 200)
    let (data, response) = try await hookCall.value
    #expect(response.statusCode == 200)
    #expect(data.isEmpty)
    let session = try #require(await host.runtime.registry.session("hook:abc123"))
    #expect(session.pendingPermission == nil)
    #expect(session.state == .working)
  }

  @Test func hookEndpointsRefuseProxiedAndBrowserRequests() async throws {
    let host = try await TestHost.start(hookTimeout: .milliseconds(200))
    defer { Task { await host.stop() } }
    let body = try hookFixture("permission-request-bash")
    for headers in [
      ["X-Forwarded-For": "100.64.0.2"],
      ["Tailscale-User-Login": "a@b"],
      ["Origin": "https://evil.example"],
    ] {
      let (_, response) = try await host.post("/hooks/claude/permission-request", body: body, headers: headers)
      #expect(response.statusCode == 403)
      let (_, event) = try await host.post("/hooks/claude/event", body: hookFixture("post-tool-use"), headers: headers)
      #expect(event.statusCode == 403)
    }
  }

  // MARK: Auth

  @Test func pairingChecksTheCodeAndTheTailscaleLogin() async throws {
    let host = try await TestHost.start(allowedLogins: ["jakob@example.com"])
    defer { Task { await host.stop() } }
    let (code, _) = try await host.runtime.devices.createPairingCode()
    let body = try WireCoding.wireEncoder().encode(PairRequest(code: code, deviceName: "Phone"))

    let (_, missing) = try await host.post("/v1/pair", body: body)
    #expect(missing.statusCode == 403) // identity required when an allow-list is set
    let (_, wrong) = try await host.post(
      "/v1/pair",
      body: body,
      headers: ["Tailscale-User-Login": "mallory@example.com"]
    )
    #expect(wrong.statusCode == 403)
    let (data, ok) = try await host.post("/v1/pair", body: body, headers: ["Tailscale-User-Login": "jakob@example.com"])
    #expect(ok.statusCode == 200)
    let paired = try WireCoding.decoder().decode(PairResponse.self, from: data)
    #expect(!paired.token.isEmpty)
    let (_, reused) = try await host.post(
      "/v1/pair",
      body: body,
      headers: ["Tailscale-User-Login": "jakob@example.com"]
    )
    #expect(reused.statusCode == 401)

    let (_, device) = try await host.get(
      "/v1/device",
      headers: ["Authorization": "Bearer \(paired.token)", "Tailscale-User-Login": "jakob@example.com"]
    )
    #expect(device.statusCode == 200)
  }

  @Test func webSocketRefusesMissingOrBadTokensAndWrongLogins() async throws {
    let host = try await TestHost.start(allowedLogins: ["jakob@example.com"], requireIdentity: false)
    defer { Task { await host.stop() } }
    let (code, _) = try await host.runtime.devices.createPairingCode()
    let paired = try await host.runtime.devices.pair(code: code, deviceName: "Phone")

    for client in [
      host.connect(token: nil),
      host.connect(token: "not-a-token"),
      host.connect(token: paired.token, headers: ["Tailscale-User-Login": "mallory@example.com"]),
    ] {
      await #expect(throws: (any Error).self) { try await client.receive(timeout: .seconds(3)) }
      // hummingbird-websocket answers every refused upgrade with 400 (docs/versions).
      #expect(client.upgradeStatusCode == 400)
    }
    let (_, revoked) = try await host.get("/v1/device", headers: ["Authorization": "Bearer not-a-token"])
    #expect(revoked.statusCode == 401)

    // The right token and login connect.
    let good = host.connect(token: paired.token, headers: ["Tailscale-User-Login": "jakob@example.com"])
    defer { good.close() }
    try await good.hello(deviceId: paired.deviceId)
    if case .snapshot = try await good.receive() {} else {
      Issue.record("expected a snapshot")
    }
  }

  @Test func firstFrameMustBeAV1HelloFromTheTokensDevice() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()

    let notHello = host.connect(token: device.token)
    try await notHello.send(.subscribe(sessionId: "fixture:auth", transcript: true, screen: false))
    #expect(try await notHello.receive() == .error(WireError(
      code: .unauthorized,
      message: "The first frame must be hello"
    )))
    await #expect(throws: (any Error).self) { try await notHello.receive(timeout: .seconds(3)) }

    let oldVersion = host.connect(token: device.token)
    try await oldVersion.send(.hello(Hello(protocolVersion: 2, deviceId: device.deviceId, lastSeq: nil)))
    guard case let .error(error) = try await oldVersion.receive() else {
      Issue.record("expected an error frame")
      return
    }
    #expect(error.code == .unsupportedVersion)
    await #expect(throws: (any Error).self) { try await oldVersion.receive(timeout: .seconds(3)) }

    let otherDevice = host.connect(token: device.token)
    try await otherDevice.hello(deviceId: "dev-someone-else")
    guard case let .error(mismatch) = try await otherDevice.receive() else {
      Issue.record("expected an error frame")
      return
    }
    #expect(mismatch.code == .unauthorized)
  }

  @Test func revokedConnectionClosesBeforeDispatchingAnotherWrite() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    try #require(try await host.runtime.devices.revoke(id: device.deviceId))
    // The close may already have reached the client.
    try? await client.send(.sendText(requestId: "w", sessionId: "fixture:docs", text: "hi"))
    await client.expectServerClose()
    // Whether the write or the host's own check came first, the client learns that it was refused, not just closed.
    #expect(client.closeCodeRaw == 1008)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  @Test func externalRevocationStopsEveryReaderOfThatDeviceOnly() async throws {
    let directory = try makeTempDirectory()
    let host = try await TestHost.start(directory: directory)
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let other = try await host.pairDevice()
    let reader = host.connect(token: device.token)
    let idle = host.connect(token: device.token)
    let survivor = host.connect(token: other.token)
    defer { reader.close(); idle.close(); survivor.close() }
    for client in [reader, idle] {
      try await client.hello(deviceId: device.deviceId)
      _ = try await client.receive()
    }
    try await survivor.hello(deviceId: other.deviceId)
    _ = try await survivor.receive()
    try await reader.send(.subscribe(sessionId: "fixture:docs", transcript: true, screen: true))
    _ = try await reader.receive { $0.screenSnapshot }

    // Independent store against the same disposable metadata, as used by the devices CLI.
    let cli = DeviceStore(directory: directory, previewKeys: FixturePreviewKeys())
    try #require(try await cli.revoke(id: device.deviceId))
    let marker = "new fixture state"
    try await host.fixture.setState(.working, preview: marker, sessionID: "docs")
    _ = try await survivor.receive { $0.updatedSession?.preview == marker ? true : nil }
    for client in [reader, idle] {
      await client.expectServerClose { frame in
        #expect(frame.updatedSession?.preview != marker)
        #expect(frame.screenSnapshot?.vt.contains(marker) != true)
      }
    }
    try await eventually { await host.runtime.server.liveClients.count == 1 }
  }

  @Test func revokedWriterDropsAlreadyQueuedFrames() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let devices = DeviceStore(directory: directory, previewKeys: FixturePreviewKeys())
    let code = try await devices.createPairingCode().code
    let device = try await devices.pair(code: code, deviceName: "Fixture")
    let outbox = Outbox()
    outbox.yield(.pong(nonce: 1))
    outbox.yield(.snapshot(seq: 2, sessions: []))
    outbox.finish()
    let delivered = Mutex(0)
    await ClientConnection.writeFrames(outbox, devices: devices, deviceId: device.deviceId) { _ in
      if delivered.withLock({ $0 += 1; return $0 }) == 1 {
        try #require(try await devices.revoke(id: device.deviceId))
      }
    }
    #expect(delivered.withLock { $0 } == 1)
  }

  @Test func healthAnswersWithoutAuth() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (data, response) = try await host.get("/v1/health")
    #expect(response.statusCode == 200)
    #expect(String(bytes: data, encoding: .utf8)?.contains(#""protocolVersion":1"#) == true)
  }
}
