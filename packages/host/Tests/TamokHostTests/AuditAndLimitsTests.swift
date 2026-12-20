import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AuditLogTests {
  @Test func appendsJSONLinesWithMode0600() async throws {
    let directory = try makeTempDirectory()
    let log = AuditLog(directory: directory)
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    let first = AuditEntry(
      time: time,
      deviceId: "dev-1",
      sessionId: "fixture:auth",
      kind: .sendText,
      byteCount: 12,
      result: "ok"
    )
    let second = AuditEntry(
      time: time,
      deviceId: "dev-1",
      sessionId: "fixture:auth",
      kind: .sendKey,
      byteCount: 0,
      result: "rateLimited"
    )
    try await log.append(first)
    try await log.append(second)

    #expect(await log.entries() == [first, second])
    #expect(SecureFile.permissions(of: log.url) == 0o600)
    let lines = try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n")
    #expect(lines.count == 2)
    #expect(lines[0].contains(#""byteCount":12"#))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct DeltaLogTests {
  func update(_ seq: UInt64) -> ServerFrame {
    .sessionRemoved(seq: seq, id: "s\(seq)")
  }

  @Test func replaysFramesAfterLastSeq() {
    var log = DeltaLog(capacity: 10, startSeq: 100)
    for _ in 0 ..< 5 {
      let seq = log.nextSeq()
      log.append(update(seq))
    }
    #expect(log.currentSeq == 105)
    #expect(log.frames(after: 102)?.compactMap(\.seq) == [103, 104, 105])
    #expect(log.frames(after: 105) == [])
    #expect(log.frames(after: 100)?.count == 5)
  }

  @Test func tooOldOrFromTheFutureNeedsASnapshot() {
    var log = DeltaLog(capacity: 3, startSeq: 100)
    for _ in 0 ..< 5 {
      let seq = log.nextSeq()
      log.append(update(seq))
    }
    // Only 103...105 are buffered.
    #expect(log.baseSeq == 102)
    #expect(log.frames(after: 101) == nil)
    #expect(log.frames(after: 102)?.compactMap(\.seq) == [103, 104, 105])
    // A seq above the current one comes from an earlier host process.
    #expect(log.frames(after: 999) == nil)
  }

  @Test func restartedHostStartsAboveOldSequenceNumbers() {
    let earlier = DeltaLog(startSeq: UInt64(Date().timeIntervalSince1970 * 1000) - 60000)
    let now = DeltaLog()
    #expect(now.currentSeq > earlier.currentSeq + 1000)
    #expect(now.frames(after: earlier.currentSeq + 5) == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct RateLimiterTests {
  @Test func allowsFivePerTenSecondsPerSession() {
    var limiter = RateLimiter(limit: 5, window: .seconds(10))
    let start = ContinuousClock.now
    var results: [Bool] = []
    for i in 0 ..< 5 {
      results.append(limiter.allow("a", at: start + .seconds(i)))
    }
    results.append(limiter.allow("a", at: start + .seconds(5)))
    results.append(limiter.allow("b", at: start + .seconds(5)))
    results.append(limiter.allow("a", at: start + .milliseconds(9999)))
    results.append(limiter.allow("a", at: start + .seconds(10)))
    #expect(results == [true, true, true, true, true, false, true, false, true])
  }

  @Test func receiptLookupFailsClosedAfterEvictionOrRestart() async {
    let gate = WriteGate()
    await gate.record(deviceId: "phone", requestId: "first", result: nil)
    #expect(await gate.receipt(deviceId: "phone", originalId: "first") == nil)
    #expect(await gate.receipt(deviceId: "other", originalId: "first")?.code == .adapterFailed)
    for index in 0 ..< 512 {
      await gate.record(deviceId: "phone", requestId: String(index), result: nil)
    }
    #expect(await gate.receipt(deviceId: "phone", originalId: "first")?.code == .adapterFailed)
    #expect(await WriteGate().receipt(deviceId: "phone", originalId: "first")?.code == .adapterFailed)
  }

  @Test func writeGateRemembersResultsByRequestId() async {
    let gate = WriteGate(limiter: RateLimiter(limit: 1, window: .seconds(10)))
    #expect(await gate.admit(deviceId: "d", requestId: "r1", sessionId: "s") == .proceed)
    let stale = WireError(code: .stalePrompt, message: "gone")
    async let concurrent = gate.admit(deviceId: "d", requestId: "r1", sessionId: "s")
    await #expect(throws: Never.self) {
      try await eventually { await gate.waitingDuplicates == 1 }
    }
    await gate.record(deviceId: "d", requestId: "r1", result: stale)
    let duplicate = await concurrent
    #expect(duplicate == .duplicate(stale))
    #expect(await gate.admit(deviceId: "d", requestId: "r1", sessionId: "s") == .duplicate(stale))
    #expect(await gate.admit(deviceId: "d", requestId: "r2", sessionId: "s") == .rateLimited)
    #expect(await gate.admit(deviceId: "other", requestId: "r2", sessionId: "t") == .proceed)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct CommandLineTests {
  @Test func parsesCommands() throws {
    #expect(try TamokCommandLine.parse(["--version"]) == .version)
    #expect(try TamokCommandLine.parse([]) == .help)
    #expect(try TamokCommandLine.parse(["serve"]) == .serve(port: nil, fixtures: false))
    #expect(try TamokCommandLine.parse(["serve", "--port", "48000", "--fixtures"]) == .serve(
      port: 48000,
      fixtures: true
    ))
    #expect(try TamokCommandLine.parse(["pair"]) == .pair())
    #expect(try TamokCommandLine.parse(["devices", "list"]) == .devicesList)
    #expect(try TamokCommandLine.parse(["devices", "revoke", "dev-1"]) == .devicesRevoke("dev-1"))
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["serve", "--port", "x"]) }
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["serve", "--bogus"]) }
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["devices"]) }
  }

  @Test func configReadsDataDirectoryFromEnvironment() throws {
    let directory = try makeTempDirectory()
    let config = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(config.dataDirectory.path == directory.path)
    #expect(config.port == HostConfig.defaultPort)
    #expect(config.hookHoldTimeout == .seconds(540))
    #expect(!config.requireTailscaleIdentity)

    try Data(#"{"allowedTailscaleLogins":["jakob@example.com"],"port":48001}"#.utf8)
      .write(to: directory.appendingPathComponent("config.json"))
    let configured = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(configured.port == 48001)
    #expect(configured.allowedTailscaleLogins == ["jakob@example.com"])
    #expect(configured.requireTailscaleIdentity)
  }
}
