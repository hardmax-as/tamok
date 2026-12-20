import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_SIZE_KEEPER"] != nil))
final class KeeperSizeTests: Sendable {
  private let requestNumber = Mutex<UInt64>(0)
  private let target = "keeper:one"
  private let sibling = "keeper:two"

  @Test func exclusivePairedGeometry() async throws {
    let env = ProcessInfo.processInfo.environment
    let binary = try #require(env["TAMOK_TEST_SIZE_KEEPER"])
    let hostBinary = try #require(env["TAMOK_TEST_SIGNED_HOST"])
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let keepers = root.appending(path: "keepers")
    let data = root.appending(path: "data")
    try SecureFile.ensureDirectory(keepers)
    try SecureFile.ensureDirectory(data)
    let first = try launch(binary, in: keepers.appending(path: "one"))
    defer { stopFixture(first) }
    let other = try launch(binary, in: keepers.appending(path: "two"))
    defer { stopFixture(other) }

    let bootstrap = try await FixtureHost.start(hostBinary, directory: keepers, data: data)
    defer { stopFixture(bootstrap.process) }
    let devices = DeviceStore(directory: data, previewKeys: FixturePreviewKeys())
    let mac = try await bootstrap.pair(code: devices.createPairingCode().code)
    let secondMac = try await bootstrap.pair(code: devices.createPairingCode().code)
    let phone = try await bootstrap.pair(code: devices.createPairingCode().code)
    let passive = try await bootstrap.connect(mac, size: true)
    let off = try await capabilities(on: passive)
    #expect(off == [.readScreen, .readTerminalHistory])
    passive.close()
    stopFixture(bootstrap.process)

    let host = try await FixtureHost.start(
      hostBinary,
      directory: keepers,
      data: data,
      managedSend: true,
      sizeDevices: [mac.deviceId, secondMac.deviceId]
    )
    defer { stopFixture(host.process) }
    try await exercise(host, mac: mac, secondMac: secondMac, phone: phone, keepers: keepers)
    try await checkRevocation(host, mac: mac, other: secondMac, devices: devices)
    let entries = await AuditLog(directory: data).entries()
    #expect(!entries.contains { $0.sessionId == sibling && $0.result == "ok" })
    #expect(entries.filter { $0.kind == .takeSize && $0.result == "ok" }.count == 5)
    #expect(entries.filter { $0.kind == .releaseSize && $0.result == "ok" }.count == 2)
    let audits = entries.filter { $0.kind == .resize && $0.result == "ok" }
    #expect(audits.map(\.deviceId) == [mac.deviceId, mac.deviceId, secondMac.deviceId])
    #expect(audits.allSatisfy { $0.sessionId == target && $0.byteCount == 0 })
  }

  private func checkRevocation(
    _ host: FixtureHost,
    mac: PairResponse,
    other: PairResponse,
    devices: DeviceStore
  ) async throws {
    let current = try await host.connect(mac, size: true)
    defer { current.close() }
    let held = try await makeOwner(current)
    try await subscribe(target, on: current)
    try await check(.take, held, on: current)
    try #require(try await devices.revoke(id: mac.deviceId))
    await current.expectServerClose()
    let next = try await host.connect(other, size: true)
    defer { next.close() }
    let grant = try await makeOwner(next)
    try await subscribe(target, on: next)
    try await checkScreen(83, 26, session: target, on: next)
    try await check(.take, grant, on: next)
    try await next.send(.subscribe(sessionId: target, transcript: false, screen: false))
    try await check(.resize(columns: 20, rows: 8), grant, on: next, expecting: .stalePrompt)
  }

  private func exercise(
    _ host: FixtureHost,
    mac: PairResponse,
    secondMac: PairResponse,
    phone: PairResponse,
    keepers: URL
  ) async throws {
    let owner = try await host.connect(mac, size: true)
    defer { owner.close() }
    let another = try await host.connect(secondMac, size: true)
    defer { another.close() }
    let observer = try await host.connect(phone)
    defer { observer.close() }
    let caps = try await capabilities(on: observer)
    #expect(caps == [.readScreen, .readTerminalHistory, .sendText, .resize])
    let a = try await makeOwner(owner)
    let b = try await makeOwner(another)
    try await subscribe(target, on: observer)
    let untouched = try await siblingPreview(observer)
    try await subscribe(target, on: owner)
    try await subscribe(target, on: another)
    try await checkScreen(120, 40, session: target, on: owner)
    try await checkScreen(120, 40, session: target, on: another)
    let unlisted = try await host.connect(phone, size: true)
    defer { unlisted.close() }
    try await check(.take, a, on: unlisted, expecting: .refused)
    try await checkConflictingOwners(a, b, owner: owner, another: another, observer: observer)
    try await checkResizeReplay(a, owner: owner, other: another)
    try await checkScreen(91, 33, session: target, on: observer)
    try await measurePTY(rows: 33, columns: 91, session: target, path: keepers.appending(path: "one"), on: owner)
    owner.close()
    let returning = try await host.connect(mac, size: true)
    defer { returning.close() }
    let fresh = try await makeOwner(returning)
    try await subscribe(target, on: returning)
    try await checkScreen(91, 33, session: target, on: returning)
    try await check(.take, a, on: returning, expecting: .stalePrompt)
    try await check(.resize(columns: 20, rows: 8), a, on: returning, expecting: .stalePrompt)
    try await transferAndRepeat(after: b, on: another)
    try await check(.take, fresh, on: returning)
    try await check(.release, fresh, on: returning)
    try await checkScreen(83, 26, session: target, on: observer)
    try await measurePTY(rows: 26, columns: 83, session: target, path: keepers.appending(path: "one"), on: returning)
    let after = try await siblingPreview(observer)
    #expect(untouched.columns == 120 && untouched.rows == 40)
    let siblingUnchanged = untouched.columns == after.columns && untouched.rows == after.rows && untouched.vt == after
      .vt
    #expect(siblingUnchanged)
  }

  private func transferAndRepeat(after previous: SizeOwner, on client: WSClient) async throws {
    let transfer = SizeOwner(epoch: previous.epoch, pane: previous.pane, claim: previous.claim + 1)
    let take = try await check(.take, transfer, on: client)
    let resize = try await check(.resize(columns: 83, rows: 26), transfer, on: client)
    let release = try await check(.release, transfer, on: client)
    try await check(.release, transfer, on: client, requestID: release)
    try await check(.take, transfer, on: client, expecting: .stalePrompt, requestID: take)
    try await check(.resize(columns: 83, rows: 26), transfer, on: client, expecting: .stalePrompt, requestID: resize)
    try await check(.resize(columns: 20, rows: 8), transfer, on: client, expecting: .stalePrompt)
  }

  private func checkResizeReplay(_ owner: SizeOwner, owner client: WSClient, other: WSClient) async throws {
    let earlier = SizeAction.resize(columns: 97, rows: 31)
    let first = try await check(earlier, owner, on: client)
    try await checkScreen(97, 31, session: target, on: other)
    try await check(.resize(columns: 91, rows: 33), owner, on: client)
    try await checkScreen(91, 33, session: target, on: other)
    let wrong = SizeOwner(epoch: owner.epoch, pane: UUID(), claim: owner.claim)
    try await check(earlier, wrong, on: client, expecting: .stalePrompt, requestID: first)
    try await check(earlier, owner, session: sibling, on: client, expecting: .stalePrompt, requestID: first)
    try await check(.resize(columns: 0, rows: 0), owner, on: client, expecting: .stalePrompt, requestID: first)
    try await check(earlier, owner, on: client, requestID: first)
  }

  private func checkConflictingOwners(
    _ a: SizeOwner,
    _ b: SizeOwner,
    owner: WSClient,
    another: WSClient,
    observer: WSClient
  ) async throws {
    let take = try await check(.take, a, on: owner)
    try await check(.take, a, on: owner, requestID: take)
    try await check(.take, b, on: another, expecting: .refused)
    try await check(.resize(columns: 19, rows: 7), a, on: observer, expecting: .refused)
    try await check(.resize(columns: 19, rows: 7), a, on: another, expecting: .stalePrompt)
    let wrongPane = SizeOwner(epoch: a.epoch, pane: UUID(), claim: a.claim)
    try await check(.resize(columns: 19, rows: 7), wrongPane, on: owner, expecting: .stalePrompt)
    try await check(.resize(columns: 19, rows: 7), a, session: sibling, on: owner, expecting: .stalePrompt)
    try await check(.resize(columns: 0, rows: 255), a, on: owner, expecting: .refused)
  }

  private func siblingPreview(_ client: WSClient) async throws -> ScreenSnapshot {
    try await subscribe(sibling, on: client)
    return try await client.receive { frame in
      frame.screenSnapshot.flatMap { $0.sessionId == sibling && $0.vt.contains("rosta$") ? $0 : nil }
    }
  }

  private func measurePTY(rows: Int, columns: Int, session: String, path: URL, on client: WSClient) async throws {
    let id = UUID().uuidString
    let output = path.appending(path: id)
    try await client.send(.sendText(requestId: id, sessionId: session, text: "stty size > " + id))
    try #require(try await client.receive { $0.writeResult(id) } == nil)
    try await eventually { (try? String(contentsOf: output, encoding: .utf8))?.hasSuffix("\n") == true }
    let measured = try String(contentsOf: output, encoding: .utf8).split(whereSeparator: \.isWhitespace)
      .compactMap { Int($0) }
    #expect(measured == [rows, columns])
  }

  private func launch(_ binary: String, in dir: URL) throws -> Process {
    try SecureFile.ensureDirectory(dir)
    let process = Process()
    process.executableURL = URL(filePath: binary)
    process.currentDirectoryURL = dir
    process.arguments = ["--managed-shell", "--size-control"]
    try process.run()
    return process
  }

  private func capabilities(on client: WSClient) async throws -> SessionCapabilities {
    try await client.receive { frame in
      if case let .snapshot(_, rows) = frame {
        return rows.first { $0.id == target }?.capabilities
      }
      return frame.updatedSession.flatMap { $0.id == target ? $0.capabilities : nil }
    }
  }

  private func makeOwner(_ client: WSClient) async throws -> SizeOwner {
    let epoch: UUID = try await client.receive {
      if case let .sizeEpoch(id) = $0 {
        id
      } else {
        nil
      }
    }
    return SizeOwner(epoch: epoch, pane: UUID(), claim: 1)
  }

  private func subscribe(_ id: String, on client: WSClient) async throws {
    try await client.send(.subscribe(sessionId: id, transcript: false, screen: true))
  }

  private func checkScreen(_ cols: Int, _ rows: Int, session: String, on client: WSClient) async throws {
    let _: Bool = try await client.receive(timeout: .seconds(12)) {
      $0.screenSnapshot.flatMap { $0.sessionId == session && $0.columns == cols && $0.rows == rows ? true : nil }
    }
  }

  @discardableResult
  private func check(
    _ action: SizeAction,
    _ owner: SizeOwner,
    session: String? = nil,
    on client: WSClient,
    expecting expected: WireErrorCode? = nil,
    requestID: String? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> String {
    let id = requestID ?? requestNumber.withLock { number in
      number += 1
      return String(number)
    }
    try await client.send(.sizeControl(requestId: id, sessionId: session ?? target, owner: owner, action: action))
    let error = try await client.receive { $0.writeResult(id) }
    #expect(error?.code == expected, sourceLocation: sourceLocation)
    return id
  }
}

@Suite(.timeLimit(.minutes(5)))
struct SizeReceiptTests {
  @Test func evictedRequestCannotBecomeANewResize() throws {
    let owner = SizeOwner(epoch: UUID(), pane: UUID(), claim: 1)
    let operation = SizeReceipts.Operation(session: "keeper:one", owner: owner, action: .resize(columns: 80, rows: 24))
    var receipts = SizeReceipts()
    for number in UInt64(1) ... 65 {
      guard case let .perform(next) = try receipts.admit(String(number), operation: operation, active: owner) else {
        Issue.record("A fresh request was treated as a replay")
        return
      }
      receipts.record(next, operation: operation, error: nil)
    }
    #expect(throws: WireError.self) { try receipts.admit("1", operation: operation, active: owner) }
    #expect(throws: WireError.self) { try receipts.admit("065", operation: operation, active: owner) }
    #expect(throws: WireError.self) { try receipts.admit("65", operation: operation, active: nil) }
    guard case .replay(nil) = try receipts.admit("65", operation: operation, active: owner) else {
      Issue.record("The live grant did not recognize its latest receipt")
      return
    }
  }
}
