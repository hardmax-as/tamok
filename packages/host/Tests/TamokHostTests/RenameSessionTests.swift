import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct RenameSessionTests {
  private func sample(_ id: String, title: String) -> SessionSummary {
    SessionSummary(
      id: id, title: title, agent: "claude", source: "fixture", cwd: "/tmp/\(id)", state: .working,
      statusSource: .heuristic, updatedAt: Date(), capabilities: [.readScreen, .sendText]
    )
  }

  @Test func renamePersistsAcrossRestartAndResetRestoresSourceTitle() async throws {
    let dir = try makeTempDirectory()
    let source = FixtureSource(id: "fixture")
    await source.add(sample("s1", title: "Original Title"))

    let registry = SessionRegistry(refreshInterval: .seconds(60), stateDirectory: dir)
    await registry.register(source)
    await registry.start()
    try await registry.rename(sessionID: "fixture:s1", title: "  Sprint\n  Release  ")
    #expect(await registry.session("fixture:s1")?.title == "Sprint Release")
    #expect(await source.recordedWrites.isEmpty)
    await registry.stop()

    // Reloading from disk preserves the custom name across host restarts.
    let reloaded = SessionRegistry(refreshInterval: .seconds(60), stateDirectory: dir)
    await reloaded.register(source)
    await reloaded.start()
    defer { Task { await reloaded.stop() } }
    #expect(await reloaded.session("fixture:s1")?.title == "Sprint Release")

    // Clearing with nil or blank restores the source's automatic title.
    try await reloaded.rename(sessionID: "fixture:s1", title: "   ")
    #expect(await reloaded.session("fixture:s1")?.title == "Original Title")

    await #expect(throws: SourceError.unknownSession("fixture:missing")) {
      try await reloaded.rename(sessionID: "fixture:missing", title: "Nope")
    }
  }

  @Test func aDeviceRenamesOverItsConnectionAndAuditOmitsTheTitleText() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.fixture.add(sample("s1", title: "Default Name"))
    await host.runtime.registry.refresh(sourceID: "fixture")
    let phone = try await host.pairDevice(name: "Phone")
    let client = host.connect(token: phone.token)
    defer { client.close() }
    try await client.hello(deviceId: phone.deviceId)
    _ = try await client.receive()

    try await client.send(.renameSession(requestId: "r1", sessionId: "fixture:s1", title: "Secret Project Name"))
    #expect(try await client.receive { $0.writeResult("r1") } == nil)
    #expect(await host.runtime.registry.session("fixture:s1")?.title == "Secret Project Name")

    try await client.send(.renameSession(requestId: "r2", sessionId: "fixture:s1", title: nil))
    #expect(try await client.receive { $0.writeResult("r2") } == nil)
    #expect(await host.runtime.registry.session("fixture:s1")?.title == "Default Name")

    let entries = await host.runtime.audit.outcomes().filter { $0.kind == .renameSession }
    #expect(entries.map(\.detail) == ["renamed", "cleared"])
    #expect(entries.map(\.byteCount) == ["Secret Project Name".utf8.count, 0])
    #expect(entries.allSatisfy { !($0.detail?.contains("Secret") ?? false) })
  }
}
