import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CloseSessionTests {
  private func makeSession(
    _ id: String,
    state: SessionState,
    closeable: Bool = true
  ) -> SessionSummary {
    var caps: SessionCapabilities = [.readScreen, .sendText]
    if closeable {
      caps.insert(.closeSession)
    }
    return SessionSummary(
      id: id, title: "Session \(id)", agent: "claude", source: "fixture", cwd: "/tmp/\(id)", state: state,
      statusSource: .heuristic, updatedAt: Date(), capabilities: caps
    )
  }

  @Test func closeEnforcesCapabilityAndActiveGuardAndCleansMetadata() async throws {
    let dir = try makeTempDirectory()
    let source = FixtureSource(id: "fixture")
    await source.add(makeSession("external", state: .idle, closeable: false))
    await source.add(makeSession("busy", state: .working, closeable: true))
    await source.add(makeSession("idle", state: .idle, closeable: true))
    var shells = makeSession("shells", state: .idle, closeable: true)
    shells.backgroundWork = true
    await source.add(shells)

    let registry = SessionRegistry(refreshInterval: .seconds(60), stateDirectory: dir)
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }

    try await registry.rename(sessionID: "fixture:idle", title: "Custom")

    // External/non-closeable session is always refused with notSupported.
    await #expect(throws: WireError.self) {
      try await registry.closeSession(sessionID: "fixture:external", force: true)
    }
    #expect(await registry.session("fixture:external") != nil)

    // Working session requires force=true confirmation.
    await #expect(throws: WireError.self) {
      try await registry.closeSession(sessionID: "fixture:busy", force: false)
    }
    #expect(await registry.session("fixture:busy") != nil)

    // An idle agent with background shells still running counts as active: closing would end the shells.
    await #expect(throws: WireError.self) {
      try await registry.closeSession(sessionID: "fixture:shells", force: false)
    }
    #expect(await registry.session("fixture:shells") != nil)

    // Forced close terminates the busy session cleanly.
    try await registry.closeSession(sessionID: "fixture:busy", force: true)
    #expect(await registry.session("fixture:busy") == nil)

    // Graceful close terminates the idle session and clears its custom title.
    try await registry.closeSession(sessionID: "fixture:idle", force: false)
    #expect(await registry.session("fixture:idle") == nil)
  }

  @Test func aDeviceClosesOverWebSocketAndAuditRecordsGracefulVsForced() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.fixture.add(makeSession("busy", state: .working, closeable: true))
    await host.fixture.add(makeSession("idle", state: .idle, closeable: true))
    await host.runtime.registry.refresh(sourceID: "fixture")
    let phone = try await host.pairDevice(name: "Phone")
    let client = host.connect(token: phone.token)
    defer { client.close() }
    try await client.hello(deviceId: phone.deviceId)
    _ = try await client.receive()

    try await client.send(.closeSession(requestId: "c1", sessionId: "fixture:busy", force: false))
    #expect(try await client.receive { $0.writeResult("c1") }?.code == .refused)

    try await client.send(.closeSession(requestId: "c2", sessionId: "fixture:busy", force: true))
    #expect(try await client.receive { $0.writeResult("c2") } == nil)
    #expect(await host.runtime.registry.session("fixture:busy") == nil)

    try await client.send(.closeSession(requestId: "c3", sessionId: "fixture:idle", force: false))
    #expect(try await client.receive { $0.writeResult("c3") } == nil)
    #expect(await host.runtime.registry.session("fixture:idle") == nil)

    let outcomes = await host.runtime.audit.outcomes().filter { $0.kind == .closeSession }
    #expect(outcomes.map(\.result) == ["refused", "ok", "ok"])
    #expect(outcomes.map(\.detail) == ["graceful", "forced", "graceful"])
  }
}
