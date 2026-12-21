import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

extension KeeperPairedTests {
  /// The only PTY reader is the fixture shell's blocking read. The calling test
  /// checks the exact bytes it receives when the local controller next types.
  func readAcrossHostReplacement(
    host: String, directory: URL, data: URL, code: String, keeper: Int32
  ) async throws -> (FixtureHost, WSClient) {
    let previous = try await pairOnEarlierHost(directory: directory, data: data, code: code)
    let fixture = try await FixtureHost.start(host, directory: directory, data: data)
    defer { stopFixture(fixture.process) }
    let device: PairResponse = if let previous {
      previous
    } else {
      try await fixture.pair(code: code)
    }
    let client = try await fixture.connect(device)
    defer { client.close() }
    // A plain shell reports no program status, so the host shows it idle by its shell heuristic (KeeperIdentityTests).
    let row = try await session(client, state: .idle, source: .heuristic)
    #expect(row.capabilities == [.readScreen, .readTerminalHistory, .park])
    #expect(row.agent == "shell")
    let page = try await historyPage(client, session: row.id)
    #expect(page.text.contains("history-row-400") && page.text.contains("shell-\(keeper)"))
    let cursor = try #require(page.older)
    // Replace the whole paired host. The position in the live keeper must survive.
    client.close()
    stopFixture(fixture.process)
    let replacement = try await FixtureHost.start(host, directory: directory, data: data)
    do {
      let returning = try await replacement.connect(device)
      _ = try await session(returning, state: .idle, source: .heuristic)
      let older = try await historyPage(returning, session: row.id, before: cursor)
      #expect(older.older == nil && older.text.contains("history-only"))
      let rows = (older.text + page.text).split(separator: "\n").filter { $0.hasPrefix("history-row-") }
      #expect(rows == (1 ... 400).map { Substring("history-row-\($0)") })
      let foreign = TerminalHistoryCursor(instance: String(repeating: "0", count: 64), offset: cursor.offset)
      await #expect(throws: KeeperHistory.expired) {
        try await historyPage(returning, session: row.id, before: foreign)
      }
      return (replacement, returning)
    } catch {
      stopFixture(replacement.process)
      throw error
    }
  }

  private func pairOnEarlierHost(directory: URL, data: URL, code: String) async throws -> PairResponse? {
    guard let binary = ProcessInfo.processInfo.environment["TAMOK_TEST_PRE_HISTORY_HOST"] else { return nil }
    let original = try await FixtureHost.start(binary, directory: directory, data: data)
    defer { stopFixture(original.process) }
    let device = try await original.pair(code: code)
    let client = try await original.connect(device)
    defer { client.close() }
    // Whether that older host already shows a plain shell as idle is not known here, so any state will do.
    let row: SessionSummary = try await client.receive { frame in
      switch frame {
      case let .snapshot(_, sessions): sessions.first { $0.id == "keeper:demo" }
      case let .sessionUpdated(_, row) where row.id == "keeper:demo": row
      default: nil
      }
    }
    #expect(row.capabilities == [.readScreen])
    return device
  }

  private func historyPage(
    _ client: WSClient,
    session: String,
    before: TerminalHistoryCursor? = nil
  ) async throws -> TerminalHistory {
    let request = UUID().uuidString
    try await client.send(.readTerminalHistory(requestId: request, sessionId: session, before: before))
    let frame: ServerFrame = try await client.receive { frame in
      switch frame {
      case .terminalHistory(request, _, _), .writeResult(request, _): frame
      default: nil
      }
    }
    if case let .writeResult(_, error?) = frame {
      throw error
    }
    guard case let .terminalHistory(_, _, page) = frame else { throw KeeperScreen.Invalid.response }
    return try #require(page)
  }
}
