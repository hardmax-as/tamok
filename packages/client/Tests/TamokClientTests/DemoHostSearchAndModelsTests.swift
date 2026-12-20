import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite("DemoHost Search and Local Models")
struct DemoHostSearchAndModelsTests {
  @Test("DemoHost returns realistic local models and searchable past sessions")
  func demoHostProvidesLocalModelsAndSearch() async throws {
    let host = DemoHost()
    let store = await MainActor.run { HostStore() }
    let connection = HostConnection(store: store, deviceId: "demo-test", makeTransport: host.transportFactory())
    await connection.start()
    defer { Task { await connection.stop() } }

    #expect(await eventually { await MainActor.run { store.hostStatus?.localModelsVersion == 1 } })
    try await connection.readLocalModels()
    let models = await MainActor.run { store.localModels ?? [] }
    #expect(models.count == 2)
    #expect(models.first?.provider == .ollama)
    #expect(models.first?.models.contains { $0.state == .loaded } == true)

    let allResults = try await connection.searchSessions("", scope: .all)
    #expect(allResults.enabled)
    #expect(allResults.results.count == 4)

    let filtered = try await connection.searchSessions("cache", scope: .all)
    #expect(filtered.results.count == 1)
    #expect(filtered.results.first?.title == "Pick a cache backend")
  }
}
