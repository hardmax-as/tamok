import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct GeminiModelWriteTests {
  @Test func refusesBusyAndPermissionStatesWithoutTyping() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let gemini = makeGeminiSession(id: "gem-busy", state: .working, capabilities: FixtureSource.allCapabilities)
    await host.fixture.add(gemini)
    await registry.refresh(sourceID: "fixture")
    let client = try await connectedClient(host)
    defer { client.close() }

    #expect(await registry.session("fixture:gem-busy")?.capabilities.contains(.switchModel) == false)
    try await client.send(.setModel(
      requestId: "gem-busy",
      sessionId: "fixture:gem-busy",
      change: ModelChange(field: .model, value: "gemini-4-carbon-medium", interrupt: true)
    ))
    #expect(try await client.receive { $0.writeResult("gem-busy") }?.code == .refused)

    var withPerm = gemini
    withPerm.state = .needsYou(reason: .permission)
    withPerm.pendingPermission = PermissionRequest(
      id: "gem-perm", kind: .toolUse, tool: "run_command", summary: "Run tests", detail: "swift test",
      askedAt: Date()
    )
    await host.fixture.add(withPerm)
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:gem-busy")?.capabilities.contains(.switchModel) == false)
    try await client.send(.setModel(
      requestId: "gem-perm",
      sessionId: "fixture:gem-busy",
      change: ModelChange(field: .model, value: "gemini-4-carbon-medium")
    ))
    #expect(try await client.receive { $0.writeResult("gem-perm") }?.code == .refused)
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["refused", "refused"])
  }

  @Test func refusesReadOnlyAndUnsafeIdentifiersWithoutTyping() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let readOnly = makeGeminiSession(id: "gem-ro", state: .idle, capabilities: [.readScreen, .readTranscript])
    await host.fixture.add(readOnly)
    await registry.refresh(sourceID: "fixture")
    let client = try await connectedClient(host)
    defer { client.close() }

    #expect(await registry.session("fixture:gem-ro")?.capabilities.contains(.switchModel) == false)
    try await client.send(.setModel(
      requestId: "gem-ro",
      sessionId: "fixture:gem-ro",
      change: ModelChange(field: .model, value: "gemini-4-carbon-medium")
    ))
    #expect(try await client.receive { $0.writeResult("gem-ro") }?.code == .notSupported)

    let writable = makeGeminiSession(id: "gem-ro", state: .idle, capabilities: FixtureSource.allCapabilities)
    await host.fixture.add(writable)
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:gem-ro")?.capabilities.contains(.switchModel) == true)

    try await client.send(.setModel(
      requestId: "gem-inject",
      sessionId: "fixture:gem-ro",
      change: ModelChange(field: .model, value: "gemini-4-neon\n/exit")
    ))
    #expect(try await client.receive { $0.writeResult("gem-inject") }?.code == .refused)

    try await client.send(.setModel(
      requestId: "gem-colon",
      sessionId: "fixture:gem-ro",
      change: ModelChange(field: .model, value: "provider:gemini-4-neon")
    ))
    #expect(try await client.receive { $0.writeResult("gem-colon") }?.code == .refused)
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["notSupported", "refused", "refused"])
  }

  @Test func switchesModelAndEffortWhenIdleAndAudits() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let gemini = makeGeminiSession(id: "gem-ok", state: .idle, capabilities: FixtureSource.allCapabilities)
    await host.fixture.add(gemini)
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:gem-ok")?.capabilities.contains(.switchModel) == true)
    let client = try await connectedClient(host)
    defer { client.close() }

    try await client.send(.setModel(
      requestId: "gem-model",
      sessionId: "fixture:gem-ok",
      change: ModelChange(field: .model, value: "gemini-4-carbon-medium")
    ))
    #expect(try await client.receive { $0.writeResult("gem-model") } == .some(nil))

    try await client.send(.setModel(
      requestId: "gem-effort",
      sessionId: "fixture:gem-ok",
      change: ModelChange(field: .effort, value: "high")
    ))
    #expect(try await client.receive { $0.writeResult("gem-effort") } == .some(nil))

    #expect(await host.fixture.recordedWrites == [
      .text(sessionID: "gem-ok", text: "/model gemini-4-carbon-medium"),
      .text(sessionID: "gem-ok", text: "/effort high"),
    ])
    #expect(await registry.session("fixture:gem-ok")?.model?.name == "gemini-4-carbon")
    #expect(await registry.session("fixture:gem-ok")?.model?.effort == "high")
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [.setModel, .setModel])
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["ok", "ok"])
  }

  private func makeGeminiSession(
    id: String,
    state: SessionState,
    capabilities: SessionCapabilities
  ) -> SessionSummary {
    SessionSummary(
      id: id,
      title: "Fix parser timeout",
      agent: "gemini",
      agentSessionID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      source: "fixture",
      cwd: "/Users/demo/dev/app",
      state: state,
      statusSource: .stateFile,
      updatedAt: Date(),
      capabilities: capabilities
    ).withModel(SessionModel(name: "gemini-4-neon", effort: "xhigh", observedAt: Date()))
  }

  private func connectedClient(_ host: TestHost) async throws -> WSClient {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return client
  }
}
