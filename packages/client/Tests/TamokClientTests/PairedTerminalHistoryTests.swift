import Foundation
import TamokClient
import TamokProtocol
import Testing

/// Real WebSocket, production phone client and zmx shell at 72×16 (scripts/test-terminal-history).
@Suite(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.environment["TAMOK_HISTORY_FIXTURE"] != nil))
struct PairedTerminalHistoryTests {
  private func fixtureDirectory() throws -> URL {
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_HISTORY_FIXTURE"])
    return URL(fileURLWithPath: path)
  }

  private func paired(in dir: URL) async throws -> (HostStore, HostConnection) {
    let port = try String(contentsOf: dir.appending(path: "port"), encoding: .utf8)
    let endpoint = try HostEndpoint(userInput: "http://127.0.0.1:" + port)
    let device = try await PairingClient().pair(endpoint: endpoint, code: "105105", deviceName: "History fixture")
    let store = HostStore()
    let phone = HostConnection(store: store, deviceId: device.deviceId) {
      WebSocketTransport(endpoint: endpoint, token: device.token)
    }
    await phone.start()
    return (store, phone)
  }

  @Test func fullScreenAgentOffersItsTranscriptAfterAnEmptyHistoryRead() async throws {
    let dir = try fixtureDirectory()
    let (store, phone) = try await paired(in: dir)
    defer { Task { await phone.stop() } }
    let id = "fixture:auth"
    await phone.subscribe(sessionId: id)
    try #require(await eventually(timeout: .seconds(15)) {
      store.screens[id]?.vt.contains("\u{1B}[?1049h") == true && store.transcripts[id]?.isEmpty == false
    })
    let screen = try #require(store.screens[id])
    var reading = TerminalHistoryReading.live
    reading.begin(at: screen)
    let request = try #require(reading.request)
    try await reading.receive(ConnectionHostClient(connection: phone).readTerminalHistory(sessionId: id), for: request)
    let capabilities = try #require(store.sessions[id]?.capabilities)
    #expect(reading.page == nil && reading.offersChat(capabilities: capabilities))
    let sameGrid = store.screens[id]?.vt == screen.vt
    #expect(sameGrid)
    try Data().write(to: dir.appending(path: "chat"))
  }

  @Test func normalAlternateAndRestoredOutput() async throws {
    let dir = try fixtureDirectory()
    let (store, phone) = try await paired(in: dir)
    defer { Task { await phone.stop() } }
    try #require(await eventually(timeout: .seconds(15)) {
      store.sessions.values.contains {
        $0.id.hasPrefix("zmx:phone-fixture~") && $0.capabilities.contains(.readTerminalHistory)
      }
    })
    let id = try #require(store.sessions.keys.first { $0.hasPrefix("zmx:phone-fixture~") })
    await phone.subscribe(sessionId: id, transcript: false)
    try #require(await eventually(timeout: .seconds(15)) { store.screens[id]?.vt.contains("NORMAL-091") == true })
    let api: any HostClient = ConnectionHostClient(connection: phone)
    let live = try #require(store.screens[id])
    #expect(live.columns == 72 && live.rows == 16)
    let earlyRowOffScreen = !live.vt.contains("NORMAL-001")
    #expect(earlyRowOffScreen)
    var reading = TerminalHistoryReading.live
    reading.begin(at: live)
    let request = try #require(reading.request)
    let stored = try #require(try await api.readTerminalHistory(sessionId: id))
    reading.receive(stored, for: request)
    let expected = (1 ... 91).map { String(format: "NORMAL-%03d", $0) }
    let orderedRows = stored.text.components(separatedBy: "\n") == expected
    #expect(orderedRows)
    try Data().write(to: dir.appending(path: "alt"))
    try #require(await eventually(timeout: .seconds(15)) { store.screens[id]?.vt.contains("ALTERNATE-091") == true })
    let alternate = try #require(store.screens[id])
    let visibleMarkers = alternate.vt.components(separatedBy: "ALTERNATE-").count - 1
    #expect(visibleMarkers == 15)
    let stillPaused = reading.frozen == live && reading.page == stored
    #expect(stillPaused)
    reading = .live
    let showsAlternate = (reading.frozen ?? alternate).vt.contains("ALTERNATE-091")
    #expect(showsAlternate)
    try await verifyEarlierScreen(alternate, in: dir, store: store, api: api)
    try Data().write(to: dir.appending(path: "restore"))
    try #require(await eventually(timeout: .seconds(15)) { store.screens[id]?.vt.contains("NORMAL-091") == true })
    let restored = try await api.readTerminalHistory(sessionId: id) == stored
    #expect(restored)
    try Data().write(to: dir.appending(path: "new"))
    try #require(await eventually(timeout: .seconds(15)) { store.screens[id]?.vt.contains("NORMAL-092") == true })
  }

  private func verifyEarlierScreen(
    _ alternate: ScreenSnapshot, in dir: URL, store: HostStore, api: any HostClient
  ) async throws {
    let id = alternate.sessionId
    var reading = TerminalHistoryReading.live
    try Data().write(to: dir.appending(path: "redraw"))
    try #require(await eventually(timeout: .seconds(15)) { store.screens[id]?.vt.contains("FRAME-") == true })
    let redrawn = try #require(store.screens[id])
    var observations = ObservedTerminalScreens()
    let instance = store.sessions[id]?.terminalInstance
    observations.record(alternate, instance: instance)
    observations.record(redrawn, instance: instance)
    reading.begin(at: redrawn, observations: observations)
    let fallbackRequest = try #require(reading.request)
    let retained = try await api.readTerminalHistory(sessionId: id)
    #expect(retained == nil)
    reading.receive(retained, for: fallbackRequest)
    let showsEarlierGrid = reading.frozen == alternate && reading.page == nil
    #expect(showsEarlierGrid)
    reading = .live
    #expect(reading.frozen == nil)
  }
}
