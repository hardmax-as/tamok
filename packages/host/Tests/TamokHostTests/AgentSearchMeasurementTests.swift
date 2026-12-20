import Foundation
@testable import TamokHost
import Testing

/// Explicit local opt-in only. Measures the production indexer against a disposable database.
@Suite(.timeLimit(.minutes(5)))
struct AgentSearchMeasurementTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_MEASURE_AGENT_SEARCH"] == "1"))
  func measureLocalIndex() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = HostConfig(dataDirectory: directory)
    config.agentSessionSearch = true
    let index = AgentSearchIndex(config: config)
    let clock = ContinuousClock()
    let cold = try await clock
      .measure { _ = try await index.search("the", scope: .all); try await index.finishRefresh() }
    let warm = try await clock
      .measure { _ = try await index.search("the", scope: .all); try await index.finishRefresh() }
    let url = await index.location
    let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    let db = try SearchDatabase(url)
    try db.rows("""
    SELECT agent, COUNT(*), SUM(messages) FROM files JOIN contents ON contents.rowid=files.rowid*2097152 GROUP BY agent
    """) { print("Index counts", $0.joined(separator: " ")) }
    print("Index bytes", bytes, "cold", cold, "warm", warm)
  }
}
