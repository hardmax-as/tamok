import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  nonisolated static var keyboardTestHost: String? {
    let environment = ProcessInfo.processInfo.environment
    if KeyboardFixture.keeper != nil {
      return environment["TAMOK_TEST_SIGNED_HOST"]
    }
    if let host = environment["TAMOK_TEST_ZMX_HOST"] {
      return host
    }
    guard environment["TAMOK_TEST_ZMX_WORKSPACE"] != nil else { return nil }
    return environment["TAMOK_TEST_SIGNED_HOST"]
  }

  func withPrivateTerminals(
    native: Bool = false, siblingWitness: Bool = false, _ run: (DisposableHost, URL, URL) async throws -> Void
  ) async throws {
    let host = try DisposableHost(
      binary: URL(filePath: #require(Self.keyboardTestHost)),
      name: "Private"
    )
    defer { try? host.remove() }
    let root = URL(filePath: "/private/tmp").appending(path: "terminal-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let sockets = try keyboardSocketDirectory(root)
    try await withKeyboardShells(root: root, native: native, siblingWitness: siblingWitness) {
      try await KeyboardFixture.start(host, sockets: sockets)
      defer { host.stop() }
      try await run(host, root, sockets)
    }
  }

  func keyboardSocketDirectory(_ root: URL) throws -> URL {
    if KeyboardFixture.keeper != nil {
      return root
    }
    let sockets = root.appending(path: "sockets")
    try FileManager.default.createDirectory(
      at: sockets, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    return sockets
  }

  func withKeyboardShells(
    root: URL, native: Bool, siblingWitness: Bool = false, run: () async throws -> Void
  ) async throws {
    if let keeper = KeyboardFixture.keeper {
      try await withKeeperWitnesses(keeper, root: root, native: native, run: run)
      return
    }
    let fixtures = try launchZmxFixtures(root: root, siblingWitness: siblingWitness)
    defer {
      if fixtures.isRunning {
        fixtures.terminate(); fixtures.waitUntilExit()
      }
    }
    let _: [Int] = try await wait("private sibling witness ready") { sample(root, "south") }
    try await run()
  }

  func launchZmxFixtures(root: URL, load: Bool = false, siblingWitness: Bool = false) throws -> Process {
    let fixtures = Process()
    fixtures.executableURL = URL(filePath: "/usr/bin/python3")
    let script = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Smoke/interactive_zmx.py")
    fixtures.arguments = [script.path, root.path] + (load ? ["load"] : [])
    if siblingWitness {
      fixtures.arguments?.append("two-witnesses")
    }
    fixtures.standardOutput = FileHandle.nullDevice
    fixtures.standardError = FileHandle.nullDevice
    try fixtures.run()
    return fixtures
  }

  @Test(.enabled(if: NativeRestoreTests.keyboardTestHost != nil))
  func signedHostRejectsStaleAndUnownedTerminalTurns() async throws {
    try await withPrivateTerminals { host, root, sockets in
      let network = WorkspaceNetwork.makeSession()
      defer { network.invalidateAndCancel() }
      let endpoint = try HostEndpoint(userInput: host.address)
      let client = PairingClient(session: network)
      let phone = try await client.pair(endpoint: endpoint, code: host.pairingCode(), deviceName: "Passive viewer")
      let tester = try await client.pair(endpoint: endpoint, code: host.pairingCode(), deviceName: "Test Mac")
      host.stop()
      try await KeyboardFixture.start(host, sockets: sockets, device: tester.deviceId)
      try await checkInteractiveTransport(
        endpoint: endpoint,
        authorized: tester,
        phone: phone,
        network: network,
        sockets: sockets
      )
      let witness = try #require(sample(root, "south"))
      #expect(witness[4] == 0)
      struct Entry: Decodable { let deviceId, sessionId, kind, result: String; let byteCount: Int }
      let data = try Data(contentsOf: host.directory.appending(path: "audit.jsonl"))
      let entries = try data.split(separator: 10).map { try JSONDecoder().decode(Entry.self, from: $0) }
      // The refused input's intent ("requested") comes before its outcome.
      let refused = entries.map(\.result) == ["requested", WireErrorCode.stalePrompt.rawValue] && entries.allSatisfy {
        $0.deviceId == tester.deviceId && KeyboardFixture.matches($0.sessionId, "south")
          && $0.kind == "terminalInput" && $0.byteCount == 1
      }
      #expect(refused)
    }
  }

  /// Exercise the production client and private signed host without directing any keys to a window.
  /// The passive fixture checks its own PTY byte count after all these connections are gone.
  func checkInteractiveTransport(
    endpoint: HostEndpoint, authorized: PairResponse, phone: PairResponse, network: URLSession, sockets: URL
  ) async throws {
    let host = workspaceHost(endpoint, device: authorized, network: network)
    let passive = workspaceHost(endpoint, device: phone, network: network)
    await host.setConnected(true)
    await passive.setConnected(true)
    do {
      let (session, instance) = try await readSouthFixture(host, passive)
      let phoneLink = InteractivePaneConnection()
      phoneLink.open(host: passive, session: session, instance: instance, pane: UUID()) { true }
      let _: Bool = try await wait("read-only device refused") {
        !phoneLink.opening && !phoneLink.attached && phoneLink.status.hasPrefix("Input unavailable") ? true : nil
      }
      let link = InteractivePaneConnection()
      func open() {
        link.open(host: host, session: session, instance: instance, pane: UUID()) { true }
      }
      open()
      let _: Bool = try await wait("test client grant") { link.attached ? true : nil }
      let reader = try #require(passive.connection)
      if KeyboardFixture.keeper == nil {
        _ = try await reader.readTerminalHistory(sessionId: session)
      }
      try await requireQuietGrant(link)
      // These operations share a single MainActor turn. There is no suspension at which the pump can drain.
      link.enqueue(Data(count: TerminalTurn.inputLimit))
      link.enqueue(Data([1]))
      #expect(!link.attached && link.status.hasPrefix("Input queue full"))
      try await Task.sleep(for: .milliseconds(100))
      open()
      let _: Bool = try await wait("reopen after overflow") { link.attached ? true : nil }
      link.enqueue(Data([2]))
      link.detach()
      await host.setConnected(false)
      await host.setConnected(true)
      let _: Bool = try await wait("workspace reconnected") { host.store.connection.isLive ? true : nil }
      #expect(!link.attached && !link.opening)
      try await checkSlowSocket(host, session: session, instance: instance)
      try await checkReplacedPeer(host, session: session, instance: instance, sockets: sockets)
    } catch {
      await host.setConnected(false)
      await passive.setConnected(false)
      throw error
    }
    await host.setConnected(false)
    await passive.setConnected(false)
  }

  private func readSouthFixture(_ host: WorkspaceHost, _ passive: WorkspaceHost) async throws -> (String, UUID) {
    let session: String = try await wait("south fixture selection") {
      KeyboardFixture.session("south", in: host.store.sessions.keys)
    }
    host.readSessions([session])
    passive.readSessions([session])
    let instance: UUID = try await wait("paired interactive test session") {
      guard host.store.screens[session] != nil, passive.store.screens[session] != nil else { return nil }
      return host.store.sessions[session]?.terminalInstance
    }
    return (session, instance)
  }

  private func requireQuietGrant(_ link: InteractivePaneConnection) async throws {
    let initial = try #require(link.grid)
    try await Task.sleep(for: .seconds(6))
    let sameGrid = link.grid == initial
    try #require(link.attached && sameGrid)
  }

  func workspaceHost(_ endpoint: HostEndpoint, device: PairResponse, network: URLSession) -> WorkspaceHost {
    let record = HostRecord(
      id: HostRecord.newID(),
      endpoint: endpoint,
      deviceId: device.deviceId,
      token: device.token,
      hostName: "Private",
      pairedAt: .now
    )
    return WorkspaceHost(
      saved: SavedWorkspaceHost(id: record.id, endpoint: endpoint, record: record),
      remembered: false,
      session: network
    )
  }

  private func testGrant(
    _ host: WorkspaceHost,
    session: String,
    instance: UUID
  ) async throws -> (URLSessionWebSocketTask, TerminalUpdate) {
    let _: Bool = try await wait("subscribed after reconnect") { host.store.screens[session] != nil ? true : nil }
    guard let window = await host.connection?.terminalWindow, let socket = host.terminalSocket?() else {
      throw Failure(step: "missing fixture transport")
    }
    socket.resume()
    let selection = TerminalSelection(window: window, pane: UUID(), session: session, instance: instance)
    try await socket.send(.data(WireCoding.wireEncoder().encode(selection)))
    guard case let .data(bytes) = try await socket.receive() else { throw Failure(step: "fixture snapshot") }
    let first = try JSONDecoder().decode(TerminalUpdate.self, from: bytes)
    guard first.grid?.isSupported == true else { throw Failure(step: "bounded first grid") }
    return (socket, first)
  }

  private func checkSlowSocket(_ host: WorkspaceHost, session: String, instance: UUID) async throws {
    let (socket, first) = try await testGrant(host, session: session, instance: instance)
    defer { socket.cancel(with: .goingAway, reason: nil) }
    // Hold the only ticket, with no consumer demand or further output queued by the terminal route.
    try await Task.sleep(for: .seconds(6))
    let stale = TerminalTurn(ticket: first.ticket, input: Data([3]))
    do {
      try await socket.send(.data(WireCoding.wireEncoder().encode(stale)))
      _ = try await socket.receive()
    } catch { return }
    throw Failure(step: "expired ticket accepted")
  }

  /// Replace only the disposable socket pathname between a grant and its first keystroke.
  private func checkReplacedPeer(_ host: WorkspaceHost, session: String, instance: UUID, sockets: URL) async throws {
    let (socket, first) = try await testGrant(host, session: session, instance: instance)
    defer { socket.cancel(with: .goingAway, reason: nil) }
    let fm = FileManager.default
    let leaf = KeyboardFixture.keeper == nil ? "" : "/keeper.v1"
    let original = sockets.appending(path: "south" + leaf)
    let held = sockets.appending(path: "original-" + UUID().uuidString)
    try fm.moveItem(at: original, to: held)
    defer { try? fm.moveItem(at: held, to: original) }
    try fm.createSymbolicLink(at: original, withDestinationURL: sockets.appending(path: "north" + leaf))
    defer { try? fm.removeItem(at: original) }
    let stale = TerminalTurn(ticket: first.ticket, input: Data([21]))
    try await socket.send(.data(WireCoding.wireEncoder().encode(stale)))
    do { _ = try await socket.receive() } catch { return }
    throw Failure(step: "replaced terminal peer accepted a turn")
  }
}
