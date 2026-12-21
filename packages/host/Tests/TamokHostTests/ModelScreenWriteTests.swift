import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ModelScreenWriteTests {
  @Test func missingEffortDoesNotConfirmPendingChange() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    await registry.markModelSent(
      "fixture:docs", change: ModelChange(field: .effort, value: "low"), baseline: []
    )
    var session = try #require(try await host.fixture.discover().first { $0.id == "docs" })
    session.model = SessionModel(name: "gpt-6-astra", observedAt: Date().addingTimeInterval(1))
    await host.fixture.add(session)
    await registry.refreshSource(of: "fixture:docs")
    #expect(await registry.session("fixture:docs")?.model?.effort == nil)
    #expect(await registry.session("fixture:docs")?.model?.pendingChange != nil)
  }

  @Test func screenConfirmationAtTheDeadlineReturnsSuccess() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let source = SlowModelScreenSource()
    await host.runtime.registry.add(source)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    try await client.send(.setModel(
      requestId: "screen-confirmed",
      sessionId: "model-screen:docs",
      change: ModelChange(field: .model, value: "gpt-6-sol")
    ))
    #expect(try await client.receive(timeout: .seconds(10)) { $0.writeResult("screen-confirmed") } == .some(nil))
    #expect(await source.writes == ["/model gpt-6-sol"])
    #expect(await host.runtime.registry.session("model-screen:docs")?.model?.name == "gpt-6-sol")
    #expect(await host.runtime.registry.session("model-screen:docs")?.model?.pendingChange == nil)
    #expect(await host.runtime.audit.entries().last?.result == "ok")
  }

  @Test func claudeAndGeminiEffortScreenConfirmationPreservesObservedModelName() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    try await host.fixture.setState(.idle, preview: nil, sessionID: "auth")
    await registry.refreshSource(of: "fixture:auth")
    await registry.markModelSent(
      "fixture:auth",
      change: ModelChange(field: .effort, value: "low"),
      baseline: []
    )
    #expect(await registry.confirmModelScreen("fixture:auth", vt: "  ⎿  Set effort level to low"))
    #expect(await registry.session("fixture:auth")?.model?.name == "claude-opus-5-5")
    #expect(await registry.session("fixture:auth")?.model?.effort == "low")
    #expect(await registry.session("fixture:auth")?.model?.pendingChange == nil)

    let gemini = SessionSummary(
      id: "gem-screen",
      title: "Screen test",
      agent: "gemini",
      agentSessionID: "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff",
      source: "fixture",
      cwd: "/Users/demo/dev/app",
      state: .idle,
      statusSource: .stateFile,
      updatedAt: Date(),
      capabilities: FixtureSource.allCapabilities
    ).withModel(SessionModel(name: "gemini-4-neon", effort: "xhigh", observedAt: Date()))
    await host.fixture.add(gemini)
    await registry.refresh(sourceID: "fixture")

    await registry.markModelSent(
      "fixture:gem-screen",
      change: ModelChange(field: .model, value: "gemini-4-carbon"),
      baseline: []
    )
    #expect(await registry.confirmModelScreen("fixture:gem-screen", vt: "Model set to Gemini 4 Carbon (Medium)"))
    #expect(await registry.session("fixture:gem-screen")?.model?.name == "gemini-4-carbon")
    #expect(await registry.session("fixture:gem-screen")?.model?.effort == "medium")

    await registry.markModelSent(
      "fixture:gem-screen",
      change: ModelChange(field: .effort, value: "high"),
      baseline: []
    )
    #expect(await registry.confirmModelScreen("fixture:gem-screen", vt: "Effort set to high"))
    #expect(await registry.session("fixture:gem-screen")?.model?.name == "gemini-4-carbon")
    #expect(await registry.session("fixture:gem-screen")?.model?.effort == "high")
  }
}

/// Keeps the old transcript settings and only confirms through a slow screen read.
private actor SlowModelScreenSource: SessionSource {
  nonisolated let id = "model-screen"
  let session = FixtureDemo.docs(source: "model-screen", now: Date()).session
  var writes: [String] = []

  func discover() async throws -> [SessionSummary] {
    [session]
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  func transcript(sessionID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    []
  }

  func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let sent = !writes.isEmpty
    if sent {
      try await Task.sleep(for: .milliseconds(3100))
    }
    return try ScreenSnapshot(
      sessionId: sessionID, columns: 80, rows: 24,
      vt: sent ? "Model changed to gpt-6-sol high for this session only"
        : Fixture.text("real/screens/codex-input-hint.txt"),
      capturedAt: Date()
    )
  }

  func send(text: String, sessionID _: String) async throws {
    writes.append(text)
  }

  func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}
