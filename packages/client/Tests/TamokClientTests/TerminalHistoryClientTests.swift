import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalHistoryClientTests {
  @Test func fullScreenWithoutRetainedRowsOffersOnlyItsOwnChatHistory() throws {
    let tui = ScreenSnapshot(sessionId: "agent", columns: 72, rows: 16, vt: "\u{1B}[?1049h", capturedAt: Date())
    let capabilities: SessionCapabilities = [.readScreen, .readTerminalHistory, .readTranscript]
    var reading = TerminalHistoryReading.live
    reading.begin(at: tui)
    let id = try #require(reading.request)
    reading.begin(at: tui)
    #expect(reading.request == id && !reading.offersChat(capabilities: capabilities))
    reading.receive(nil, for: id)
    #expect(reading.page == nil && reading.frozen == nil && reading.offersChat(capabilities: capabilities))
    #expect(!reading.offersChat(capabilities: [.readScreen]))
    #expect(TerminalHistoryReading.live.offersChat(capabilities: [.readScreen, .readTranscript]))
    // Ordinary pans of the same empty grid must not exhaust the host's read limit.
    reading.begin(at: tui)
    #expect(reading.request == nil)
    reading = .live
    reading.begin(at: tui)
    let next = try #require(reading.request)
    reading = .live
    reading.receive(TerminalHistory(text: "late", columns: 72), for: next)
    #expect(reading.frozen == nil && reading.page == nil)
  }

  @Test func rejectsAnotherSessionsPageEvenWithTheRightRequestID() async {
    var row = Fixtures.session("requested", .idle)
    row.capabilities.insert(.readTerminalHistory)
    let selected = row
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [selected])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .readTerminalHistory(id, _, _): [
            .terminalHistory(requestId: id, sessionId: "sibling", page: TerminalHistory(text: "sibling", columns: 72)),
            .writeResult(requestId: id, error: nil),
          ]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "test", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    #expect(await eventually { store.sessions[selected.id] != nil })
    let client: any HostClient = ConnectionHostClient(connection: connection)
    await #expect(throws: ConnectionError.self) { try await client.readTerminalHistory(sessionId: selected.id) }
    await connection.stop()
  }

  @Test(arguments: [false, true]) func retainedOutputUsesOnlyAnAdvertisedRead(supported: Bool) async throws {
    var row = Fixtures.session("terminal", .idle)
    if supported {
      row.capabilities.insert(.readTerminalHistory)
    }
    let session = row
    let cursor = TerminalHistoryCursor(instance: String(repeating: "a", count: 64), offset: 42)
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [session])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .readTerminalHistory(id, sessionId, before):
          [
            .terminalHistory(requestId: id, sessionId: sessionId, page: TerminalHistory(
              text: before == cursor ? "oldest" : "early\u{1B}]52;c;fixture\u{7}\nnewest", columns: 72,
              older: before == nil ? cursor : nil
            )),
            .writeResult(requestId: id, error: nil),
          ]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "test", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    #expect(await eventually { store.sessions["terminal"] != nil })
    let client: any HostClient = ConnectionHostClient(connection: connection)
    if supported {
      let page = try await client.readTerminalHistory(sessionId: "terminal")
      #expect(page?.text == "early\nnewest" && page?.older == cursor)
      let older = try await client.readTerminalHistory(sessionId: "terminal", before: page?.older)
      #expect(older?.text == "oldest" && older?.older == nil)
    } else {
      await #expect(throws: ConnectionError.self) { try await client.readTerminalHistory(sessionId: "terminal") }
    }
    let sent = await factory.all.first?.sent ?? []
    let operations = sent.filter {
      switch $0 {
      case .ping, .hello: false
      default: true
      }
    }
    #expect(operations.count == (supported ? 2 : 0))
    #expect(store.screens.isEmpty)
    await connection.stop()
  }
}
