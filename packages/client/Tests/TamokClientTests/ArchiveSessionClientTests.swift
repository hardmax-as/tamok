import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Archiving a finished session from the phone, against the demo host, which refuses as a real host does.
@Suite(.timeLimit(.minutes(5)))
struct ArchiveSessionClientTests {
  @Test func theDemoHostArchivesOnlyAFinishedSession() async throws {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo-device", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await eventually { store.connection == .live }
    await #expect(throws: ConnectionError.self, "a working session is not archived") {
      try await connection.archive(sessionId: "demo-parser")
    }
    try await connection.archive(sessionId: "demo-ci")
    #expect(await eventually { store.sessions["demo-ci"]?.parking != nil })
    await connection.stop()
  }
}
