import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Audited writes record their intent before any effect. A log that cannot take the intent stops the write
/// with zero input; a log that fails after the effect never turns an applied write into a retryable refusal.
@Suite(.timeLimit(.minutes(1)))
struct AuditIntentTests {
  @Test func anUnrecordableIntentStopsEveryWriteBeforeAnyInput() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    try Self.breakLog(host.runtime.audit)

    let writes: [(String, ClientFrame)] = [
      ("text", .sendText(requestId: "text", sessionId: "fixture:docs", text: "synthetic text")),
      ("key", .sendKey(requestId: "key", sessionId: "fixture:auth", key: .enter)),
      ("paste", .paste(requestId: "paste", sessionId: "fixture:tests", text: "synthetic paste")),
      ("stop", .interruptAndSend(requestId: "stop", sessionId: "fixture:docs", text: "synthetic stop")),
    ]
    for (requestId, frame) in writes {
      try await client.send(frame)
      let result = try await client.receive { $0.writeResult(requestId) }
      #expect(result == .some(AuditLog.unavailable), "\(requestId) is refused as not run")
    }
    #expect(await host.fixture.recordedWrites.isEmpty, "no input reached a session")
  }

  @Test func anOutcomeThatCannotBeRecordedStillReportsTheAppliedWriteOnce() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let audit = host.runtime.audit
    await host.fixture.delayNextText(.milliseconds(500))

    try await client.send(.sendText(requestId: "late", sessionId: "fixture:docs", text: "synthetic text"))
    try await eventually { await audit.entries().last?.result == AuditEntry.requested }
    // The log fails while the text is on its way to the session.
    let kept = audit.url.deletingLastPathComponent().appending(path: "audit-before-failure.jsonl")
    try FileManager.default.moveItem(at: audit.url, to: kept)
    try Self.breakLog(audit)

    let result = try await client.receive { $0.writeResult("late") }
    #expect(result == .some(nil), "an applied write is not reported as a refusal the client could resend")
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "docs", text: "synthetic text")])
    #expect(await audit.unrecordedOutcomes == 1)
    let intent = try String(contentsOf: kept, encoding: .utf8)
    #expect(intent.contains(#""kind":"sendText""#) && intent.contains(#""result":"requested""#))
    #expect(!intent.contains("synthetic"), "the log never holds the text")
  }

  @Test func terminalInputNeedsItsIntentOnDisk() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let server = host.runtime.server
    let window = UUID(), connection = UUID()
    let session = "fixture:docs"
    let selection = TerminalSelection(window: window, pane: UUID(), session: session, instance: UUID())
    await server.terminalOwners.open(device: "mac", connection: connection, window: window)
    await server.terminalOwners.observe(connection: connection, session: session, enabled: true)
    let lease = try await server.terminalOwners.take(selection, device: "mac")
    let terminal = TerminalOwnerTests.Counter()

    try Self.breakLog(host.runtime.audit)
    await #expect(throws: AuditLog.unavailable) {
      try await server.terminalTurn(
        lease,
        input: Data("ls".utf8),
        device: "mac",
        session: session,
        terminal: terminal
      )
    }
    #expect(terminal.count.withLock { $0 } == 0, "no byte reached the terminal")

    try FileManager.default.removeItem(at: host.runtime.audit.url)
    try await server.terminalTurn(
      lease,
      input: Data("ls".utf8),
      device: "mac",
      session: session,
      terminal: terminal
    )
    #expect(terminal.count.withLock { $0 } == 2)
    let entries = await host.runtime.audit.entries()
    #expect(entries.map(\.result) == [AuditEntry.requested, "ok"])
    #expect(entries.allSatisfy { $0.kind == .terminalInput && $0.byteCount == 2 })
  }

  /// Makes the log's file unwritable: its path becomes a directory.
  private static func breakLog(_ audit: AuditLog) throws {
    try FileManager.default.createDirectory(at: audit.url, withIntermediateDirectories: true)
  }
}
