import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

extension KeeperPairedTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_UPGRADE_DRIVER"] != nil))
  func pairedHostUpgrade() async throws {
    let env = ProcessInfo.processInfo.environment
    let old = try #require(env["TAMOK_UPGRADE_OLD"])
    let new = try #require(env["TAMOK_UPGRADE_NEW"])
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let keepers = root.appending(path: "keepers")
    let data = root.appending(path: "data")
    try SecureFile.ensureDirectory(keepers)
    try SecureFile.ensureDirectory(data)
    let worker = Process()
    worker.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    worker.arguments = try [#require(env["TAMOK_UPGRADE_DRIVER"])]
    worker.currentDirectoryURL = root
    try worker.run()
    defer { stopFixture(worker) }
    let exchange = RecoveryExchange(root: root, worker: worker)
    _ = try await exchange.marker("ready")

    let (device, id) = try await startOnOlderHost(old, keepers: keepers, data: data, exchange: exchange)
    let replacement = try await FixtureHost.start(new, directory: keepers, data: data)
    defer { stopFixture(replacement.process) }
    let returning = try await replacement.connect(device)
    defer { returning.close() }
    let resumed = try await session(returning, state: .working)
    try #require(resumed.id == id && resumed.capabilities == [.readScreen])
    try await refuseWrite(returning, id: resumed.id)
    try await returning.send(.subscribe(sessionId: resumed.id, transcript: false, screen: true))
    let live = try await returning.receive { frame -> Bool? in
      guard let screen = frame.screenSnapshot, screen.sessionId == resumed.id,
            screen.columns == 87, screen.rows == 26, screen.vt.contains("START")
      else { return nil }
      return !screen.vt.contains("COMPLETE")
    }
    try #require(live)
    try Data().write(to: root.appending(path: "online"))
    try await exchange.capture(exchange.marker("final"), from: returning, phase: "final")
    try await eventually(timeout: .seconds(10)) { !worker.isRunning }
    try #require(worker.terminationStatus == 0)
    print("paired upgrade: old=status idle→working new=status+readScreen writesRefused=2 pairings=1")
    let receipt = try #require(env["TAMOK_UPGRADE_RECEIPT"])
    try Data("pairedHostUpgrade passed\n".utf8).write(to: URL(fileURLWithPath: receipt), options: .withoutOverwriting)
  }

  private func startOnOlderHost(
    _ old: String, keepers: URL, data: URL, exchange: RecoveryExchange
  ) async throws -> (PairResponse, String) {
    let (code, _) = try await DeviceStore(directory: data).createPairingCode()
    let original = try await FixtureHost.start(old, directory: keepers, data: data)
    defer { stopFixture(original.process) }
    let device = try await original.pair(code: code)
    let first = try await original.connect(device)
    defer { first.close() }
    let idle = try await session(first, state: .idle)
    try #require(idle.capabilities.isEmpty && idle.agent == "fixture")
    try await refuseWrite(first, id: idle.id)
    try Data().write(to: exchange.root.appending(path: "go"))
    let working = try await session(first, state: .working, deltaOnly: true)
    try #require(working.id == idle.id && working.capabilities.isEmpty)
    first.close()
    stopFixture(original.process)
    try #require(!original.process.isRunning)
    try Data().write(to: exchange.root.appending(path: "offline"))
    _ = try await exchange.marker("advanced")
    return (device, idle.id)
  }

  private func refuseWrite(_ client: WSClient, id: String) async throws {
    try await client.send(.sendText(requestId: "refusal", sessionId: id, text: "unused"))
    let refused = try await client.receive { $0.writeResult("refusal") }
    try #require(refused?.code == .notSupported)
  }
}
