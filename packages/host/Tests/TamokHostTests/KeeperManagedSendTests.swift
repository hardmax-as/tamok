import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_SIGNED_HOST"] != nil))
struct KeeperManagedSendTests {
  let env = ProcessInfo.processInfo.environment

  @Test func pairedSendAndReconnect() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "keepers")
    let data = root.appending(path: "data")
    try SecureFile.ensureDirectory(directory)
    try SecureFile.ensureDirectory(data)
    let host = try #require(env["TAMOK_TEST_SIGNED_HOST"])
    let binary = try #require(env["TAMOK_TEST_KEEPER"])
    let target = directory.appending(path: "one")
    let sibling = directory.appending(path: "two")
    let first = try launch(binary, in: target)
    defer { stopFixture(first) }
    let second = try launch(binary, in: sibling)
    defer { stopFixture(second) }

    let device = try await observeWithSendOff(host, directory: directory, data: data)
    let controller = try await FixtureHost.start(
      host, directory: directory, data: data, managedSend: true, sizeDevices: [device.deviceId]
    )
    defer { stopFixture(controller.process) }
    let client = try await controller.connect(device)
    defer { client.close() }
    let writable = try await row("one", on: client)
    try #require(writable.capabilities == [.readScreen, .readTerminalHistory, .sendText, .park, .closeSession])
    try await checkRefusals(client, directory: directory, row: writable)
    let spectator = try await controller.connect(device)
    defer { spectator.close() }
    let other = try await row("two", on: spectator)
    #expect(other.capabilities == writable.capabilities)
    let before = try await screen(other.id, on: spectator)
    let targetBefore = try await screen(writable.id, on: spectator)
    let command = "printf '%s\\n' 'first\nsecond' >> received && stty size > size"
    let send = ClientFrame.sendText(requestId: "one-tap", sessionId: writable.id, text: command)
    try await client.send(send)
    #expect(try await client.receive { $0.writeResult("one-tap") } == nil)
    // A restoring client repeats the same action ID after reconnecting.
    client.close()
    let returning = try await controller.connect(device)
    defer { returning.close() }
    try await returning.send(send)
    #expect(try await returning.receive { $0.writeResult("one-tap") } == nil)
    try await eventually { FileManager.default.fileExists(atPath: target.appending(path: "size").path) }
    #expect(try String(contentsOf: target.appending(path: "size"), encoding: .utf8) == "40 120\n")
    #expect(try String(contentsOf: target.appending(path: "received"), encoding: .utf8) == "first\nsecond\n")
    let targetAfter = try await screen(writable.id, on: returning)
    #expect(targetBefore.columns == targetAfter.columns && targetBefore.rows == targetAfter.rows)
    // A fresh subscribe replaces the prior stream and forces its first snapshot.
    let after = try await screen(other.id, on: spectator)
    #expect(before.sessionId == after.sessionId && before.vt == after.vt)
    #expect(before.columns == after.columns && before.rows == after.rows)
    #expect(!FileManager.default.fileExists(atPath: sibling.appending(path: "received").path))
    #expect(!FileManager.default.fileExists(atPath: target.appending(path: "refused").path))
    await checkSendAudit(data, bytes: command.utf8.count, session: writable.id)
  }

  private func checkSendAudit(_ data: URL, bytes: Int, session: String) async {
    let entries = await AuditLog(directory: data).entries().filter { $0.kind == .sendText }
    // Each send's intent ("requested") comes before its outcome.
    let outcomes = ["notSupported", "refused", "refused", "ok"]
    #expect(entries.map(\.result) == outcomes.flatMap { [AuditEntry.requested, $0] })
    #expect(entries.last?.byteCount == bytes && entries.last?.sessionId == session)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_PRE_SEND_KEEPER"] != nil))
  func olderManagedKeeperRetainsPreviewWithOptIn() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "keepers")
    let data = root.appending(path: "data")
    try SecureFile.ensureDirectory(directory)
    try SecureFile.ensureDirectory(data)
    let child = try launch(#require(env["TAMOK_TEST_PRE_SEND_KEEPER"]), in: directory.appending(path: "old"))
    defer { stopFixture(child) }
    let host = try await FixtureHost.start(
      #require(env["TAMOK_TEST_SIGNED_HOST"]),
      directory: directory,
      data: data,
      managedSend: true,
      sizeDevices: ["separately-paired-mac"]
    )
    defer { stopFixture(host.process) }
    let (code, _) = try await DeviceStore(directory: data).createPairingCode()
    let client = try await host.connect(host.pair(code: code))
    defer { client.close() }
    let old = try await row("old", on: client)
    #expect(old.capabilities == [.readScreen, .park])
    #expect(try await screen(old.id, on: client).columns == 120)
  }

  private func checkRefusals(_ client: WSClient, directory: URL, row: SessionSummary) async throws {
    let keepers = KeeperDirectory(path: directory.path)
    let endpoint = try #require(keepers.endpoints()["one"])
    // Fill every free viewer slot with read-only observers, beside the host's own status watch. An admitted watcher
    // gets its first status row; the keeper turns away the first connection it has no slot for. The slot count is
    // counted, not assumed: it was four until TAM-163 made it six, and this test then sent into a free slot.
    var observers: [FileHandle] = []
    defer { for observer in observers {
      try? observer.close()
    } }
    while true {
      try #require(observers.count < 16, "the keeper admitted every watcher")
      guard let observer = keepers.connect(endpoint, name: "one", request: .watch) else { break }
      guard await KeeperInput.receipt(observer) != nil else {
        try? observer.close()
        break
      }
      observers.append(observer)
    }
    // Six slots: the host's status watch and five observers. A different count means the keeper's slots or the
    // host's use of them changed; the busy refusal below still holds either way.
    #expect(observers.count == 5, "the keeper admitted \(observers.count) observers beside the host's watch")
    try await client.send(.sendText(requestId: "busy", sessionId: row.id, text: "touch refused"))
    let busy = try await client.receive { $0.writeResult("busy") }
    #expect(busy?.code == .refused && busy?.noSessionInput == true)
    try await client.send(.sendText(requestId: "control-byte", sessionId: row.id, text: "touch refused\u{1b}"))
    let invalid = try await client.receive { $0.writeResult("control-byte") }
    #expect(invalid?.code == .refused && invalid?.noSessionInput == true)
  }

  private func observeWithSendOff(_ host: String, directory: URL, data: URL) async throws -> PairResponse {
    let (code, _) = try await DeviceStore(directory: data).createPairingCode()
    let observer = try await FixtureHost.start(host, directory: directory, data: data)
    defer { stopFixture(observer.process) }
    let device = try await observer.pair(code: code)
    let readOnly = try await observer.connect(device)
    defer { readOnly.close() }
    let original = try await row("one", on: readOnly)
    #expect(original.capabilities == [.readScreen, .readTerminalHistory, .park])
    try await readOnly.send(.sendText(requestId: "off", sessionId: original.id, text: "touch refused"))
    #expect(try await readOnly.receive { $0.writeResult("off") }?.code == .notSupported)
    let initial = try await screen(original.id, on: readOnly)
    #expect(initial.columns == 120 && initial.rows == 40)
    return device
  }

  private func launch(_ binary: String, in directory: URL) throws -> Process {
    try SecureFile.ensureDirectory(directory)
    let keeper = Process()
    keeper.executableURL = URL(fileURLWithPath: binary)
    keeper.arguments = ["--managed-shell"]
    keeper.currentDirectoryURL = directory
    try keeper.run()
    return keeper
  }

  private func row(_ name: String, on client: WSClient) async throws -> SessionSummary {
    try await client.receive { frame in
      let id = "keeper:" + name
      if case let .snapshot(_, sessions) = frame {
        return sessions.first { $0.id == id }
      }
      return frame.updatedSession.flatMap { $0.id == id ? $0 : nil }
    }
  }

  private func screen(_ id: String, on client: WSClient) async throws -> ScreenSnapshot {
    try await client.send(.subscribe(sessionId: id, transcript: false, screen: true))
    return try await client.receive { frame in
      frame.screenSnapshot.flatMap { $0.sessionId == id && $0.vt.contains("rosta$") ? $0 : nil }
    }
  }
}
