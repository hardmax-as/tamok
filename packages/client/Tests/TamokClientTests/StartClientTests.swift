import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct StartClientTests {
  @Test func optionsAreReadOnlyAndOneTapStartsOnTheChosenHost() async throws {
    let store = HostStore()
    let host = DemoHost()
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    defer { Task { await connection.stop() } }
    #expect(await connection.waitUntilLive(timeout: .seconds(3)))
    let before = await host.sessions.count
    let client: any HostClient = ConnectionHostClient(connection: connection)
    let options = try await client.readStartOptions(repoId: "/Users/demo/dev/infra", path: "/Users/demo/dev/infra")
    #expect(!options.targets.isEmpty)
    #expect(options.managedShell == nil)
    let place = StartPlace(repoId: options.repoId, path: options.path)
    await #expect(throws: ConnectionError.server(WireError(code: .notSupported, message: "Keeper unavailable."))) {
      try await connection.startManagedShell(place: place, shell: "/bin/bash", requestId: "demo-shell")
    }
    #expect(await host.sessions.count == before)
    let target = try #require(options.targets.first)
    let request = StartSessionRequest(
      sourceId: target.sourceId, targetId: target.id,
      place: place, agent: .codex, brief: "First prompt\nexactly"
    )
    let result = try await client.startSession(request)
    let sessionId = try #require(result.sessionId)
    #expect(await host.sessions.count == before + 1)
    #expect(await host.transcripts[sessionId]?.first?.text == request.brief)
  }

  @Test func aDisconnectedClientDoesNotQueueStarts() async {
    let connection = HostConnection(store: HostStore(), deviceId: "test", makeTransport: DemoHost().transportFactory())
    await #expect(throws: ConnectionError.notConnected) {
      try await connection.startSession(StartSessionRequest(
        sourceId: "demo", targetId: "demo", place: StartPlace(repoId: "/repo", path: "/repo"), agent: .claude,
        brief: "go"
      ))
    }
  }
}
