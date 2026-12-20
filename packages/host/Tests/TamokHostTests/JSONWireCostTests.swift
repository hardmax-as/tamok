import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// An opt-in release benchmark. The paired device and server live only for this run.
@Suite(.timeLimit(.minutes(5)))
struct JSONWireCostTests {
  static let environment = ProcessInfo.processInfo.environment
  static let enabled = environment["TAMOK_WIRE_SAMPLE"] != nil
  static let warmups = 5
  static let runs = 41
  static let sessionID = "wire:sample-0"

  @Test(.enabled(if: Self.enabled)) func reconnectAndPrepareFrames() async throws {
    let path = try #require(Self.environment["TAMOK_WIRE_SAMPLE"])
    let directory = try URL(filePath: #require(Self.environment["TAMOK_WIRE_CORPUS"]))
    let marker = Data("{\"tamokScrubbedWireBenchmark\":1}".utf8)
    guard BoundedFile.firstLine(path, maxBytes: marker.count + 1) == marker else { throw BenchError.unscrubbed }
    if Self.environment["TAMOK_WIRE_LIMIT_ONLY"] == "1" {
      try saveLimitPage(sampleEntries(path), directory: directory)
      return
    }
    let host = try await TestHost.start()
    do {
      let pair = try await host.pairDevice()
      for count in [20, 128] {
        let source = WireBenchSource(path: path, count: count - 3)
        await host.runtime.registry.add(source)
        try await sample(host, pair: pair, count: count, directory: directory)
        if count == 20 {
          try await sampleResume(host, pair: pair, directory: directory)
        }
      }
      try profilePages(path, directory: directory)
      let screen = try #require(try await host.fixture.screen(sessionID: "auth"))
      try save(.screen(SubscriptionStreams.fitted(screen)), "screen-fixture", directory)
      let packet = try #require(Self.environment["TAMOK_WIRE_ROSTA_SCREEN"])
      let handle = try FileHandle(forReadingFrom: URL(filePath: packet))
      defer { try? handle.close() }
      var rosta = try await KeeperScreen.read(handle, sessionID: "keeper:wire-fixture")
      try save(.screen(SubscriptionStreams.fitted(rosta)), "screen-rosta", directory)
      let line = "fixture row " + String(repeating: "x", count: 66) + "\r\n"
      rosta.vt = String(String(repeating: line, count: 1 + WireLimits.maxScreenBytes / line.utf8.count)
        .prefix(WireLimits.maxScreenBytes))
      try save(.screen(SubscriptionStreams.fitted(rosta)), "screen-limit", directory)
    } catch {
      await host.stop()
      throw error
    }
    await host.stop()
  }

  private func sample(_ host: TestHost, pair: PairResponse, count: Int, directory: URL) async throws {
    var inbox: [Double] = []
    var chat: [Double] = []
    for run in 0 ..< Self.warmups + Self.runs {
      let capture = run == Self.warmups + Self.runs - 1
      let start = ContinuousClock.now
      let client = host.connect(token: pair.token)
      defer { client.close() }
      try await client.hello(deviceId: pair.deviceId)
      guard case let .snapshot(seq, rows) = try await client.receive(), rows.count == count else {
        throw BenchError.unexpectedFrame
      }
      let first = Self.milliseconds(start.duration(to: .now))
      let subscribe = ClientFrame.subscribe(sessionId: Self.sessionID, transcript: true, screen: false)
      try await client.send(subscribe)
      var beforePage: [ServerFrame] = []
      let page = try await client.receive(timeout: .seconds(30)) { frame -> ServerFrame? in
        if case let .transcript(_, entries, true) = frame, !entries.isEmpty {
          return frame
        }
        if capture {
          beforePage.append(frame)
        }
        return nil
      }
      let last = Self.milliseconds(start.duration(to: .now))
      if run >= Self.warmups {
        inbox.append(first)
        chat.append(last)
      }
      if capture {
        try save(.snapshot(seq: seq, sessions: rows), "snapshot-\(count)", directory)
        try WireCoding.wireEncoder().encode(beforePage).write(to: directory.appending(path: "sideband-\(count).json"))
        print("WIRE_SIDEBAND sessions=\(count) frames=\(beforePage.count)")
        try save(page, "transcript-first", directory)
        try WireCoding.wireEncoder().encode(subscribe).write(to: directory.appending(path: "subscribe.json"))
        let hello = ClientFrame.hello(Hello(
          deviceId: String(repeating: "x", count: pair.deviceId.utf8.count),
          lastSeq: nil
        ))
        try WireCoding.wireEncoder().encode(hello).write(to: directory.appending(path: "hello.json"))
      }
    }
    Self.report("connect-inbox-\(count)", inbox)
    Self.report("connect-chat-\(count)", chat)
  }

  private func sampleResume(_ host: TestHost, pair: PairResponse, directory: URL) async throws {
    let first = host.connect(token: pair.token)
    defer { first.close() }
    try await first.hello(deviceId: pair.deviceId)
    let checkpoint = try #require(try await first.receive().seq)
    first.close()
    try await host.fixture.setState(.working, preview: nil, sessionID: "docs")
    await host.runtime.registry.refresh(sourceID: host.fixture.id)
    let hello = ClientFrame.hello(Hello(
      deviceId: String(repeating: "x", count: pair.deviceId.utf8.count), lastSeq: checkpoint
    ))
    try WireCoding.wireEncoder().encode(hello).write(to: directory.appending(path: "hello-resume.json"))
    var times: [Double] = []
    for run in 0 ..< Self.warmups + Self.runs {
      let start = ContinuousClock.now
      let client = host.connect(token: pair.token)
      defer { client.close() }
      try await client.hello(deviceId: pair.deviceId, lastSeq: checkpoint)
      let delta = try await client.receive()
      let elapsed = Self.milliseconds(start.duration(to: .now))
      guard case let .sessionUpdated(_, session) = delta, session.id == "fixture:docs" else {
        throw BenchError.unexpectedFrame
      }
      if run == 0 {
        try save(delta, "resume-delta", directory)
      }
      if run >= Self.warmups {
        times.append(elapsed)
      }
    }
    Self.report("resume-one-delta", times)
  }

  private func sampleEntries(_ path: String) throws -> [TranscriptEntry] {
    let data = try #require(BoundedFile.tail(path, maxBytes: 32 * 1024 * 1024))
    return ClaudeParsers.transcript(data, limit: Int.max).map(SubscriptionStreams.capped)
  }

  private func profilePages(_ path: String, directory: URL) throws {
    let entries = try sampleEntries(path)
    let limit = ClientConnection.transcriptLimit
    var largest = Data()
    var pageCount = 0
    for offset in stride(from: 0, to: entries.count, by: limit) {
      let batch = Array(entries[offset ..< min(entries.count, offset + limit)])
      for frame in SubscriptionStreams.transcriptFrames(Self.sessionID, batch, replace: true) {
        let encoded = try WireCoding.wireEncoder().encode(frame)
        guard encoded.count <= WireLimits.maxFrameBytes else { throw BenchError.oversized }
        if encoded.count > largest.count {
          largest = encoded
        }
        pageCount += 1
      }
    }
    try saveLimitPage(entries, directory: directory)
    guard !largest.isEmpty else { throw BenchError.unexpectedFrame }
    try largest.write(to: directory.appending(path: "transcript-largest.json"))
    print("WIRE_SHAPE entries=\(entries.count) candidate_pages=\(pageCount) largest=\(largest.count)")
    var reads: [Double] = [], parses: [Double] = [], sizing: [Double] = []
    let cap = ClaudeCodeEnricher.Configuration(claudeExecutable: nil).transcriptTailBytes
    for run in 0 ..< Self.warmups + Self.runs {
      let start = ContinuousClock.now
      guard let tail = BoundedFile.tail(path, maxBytes: cap) else { throw BenchError.unexpectedFrame }
      let read = ContinuousClock.now
      let latest = ClaudeParsers.transcript(tail, limit: limit).map(SubscriptionStreams.capped)
      let parsed = ContinuousClock.now
      let frames = SubscriptionStreams.transcriptFrames(Self.sessionID, latest, replace: true)
      let end = ContinuousClock.now
      guard !latest.isEmpty, !frames.isEmpty else { throw BenchError.unexpectedFrame }
      if run >= Self.warmups {
        reads.append(Self.milliseconds(start.duration(to: read)))
        parses.append(Self.milliseconds(read.duration(to: parsed)))
        sizing.append(Self.milliseconds(parsed.duration(to: end)))
      }
      if run == 0 {
        print("WIRE_TAIL bytes=\(tail.count) entries=\(latest.count) pages=\(frames.count)")
      }
    }
    Self.report("warm-tail-read", reads)
    Self.report("jsonl-parse-and-cap", parses)
    Self.report("page-sizing", sizing)
  }

  /// Keep chronological order but select the longest entries to exercise the wire cap.
  private func saveLimitPage(_ entries: [TranscriptEntry], directory: URL) throws {
    let encoder = WireCoding.wireEncoder()
    let sizes = try entries.enumerated().map { try (index: $0.offset, bytes: encoder.encode($0.element).count) }
    let largest = sizes.sorted { $0.bytes > $1.bytes }.prefix(ClientConnection.transcriptLimit)
    let selected = largest.map(\.index).sorted().map { entries[$0] }
    let frames = SubscriptionStreams.transcriptFrames(Self.sessionID, selected, replace: true)
    let pages = try frames.map { try encoder.encode($0) }
    let page = try #require(pages.max { $0.count < $1.count })
    guard page.count <= WireLimits.maxFrameBytes else { throw BenchError.oversized }
    try page.write(to: directory.appending(path: "transcript-limit.json"))
  }

  private func save(_ frame: ServerFrame, _ label: String, _ directory: URL) throws {
    let bytes = try WireCoding.wireEncoder().encode(frame.withCompactPullRequests)
    guard bytes.count <= WireLimits.maxFrameBytes else { throw BenchError.oversized }
    try bytes.write(to: directory.appending(path: label + ".json"))
  }

  static func milliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
  }

  static func report(_ name: String, _ times: [Double]) {
    let sorted = times.sorted()
    let p95 = Int(ceil(Double(sorted.count) * 0.95)) - 1
    print("WIRE_HOST \(name) n=\(times.count) median_ms=\(sorted[sorted.count / 2]) p95_ms=\(sorted[p95])")
  }

  enum BenchError: Error { case unexpectedFrame, oversized, unscrubbed }
}

/// Real Claude tail reader behind the test host's registry. Every reconnect requests the production entry limit.
private struct WireBenchSource: SessionSource {
  let id = "wire"
  let path: String
  let count: Int
  let reader = ClaudeCodeEnricher(configuration: .init(claudeExecutable: nil), runner: ProcessCommandRunner())

  func discover() -> [SessionSummary] {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let templates = [FixtureDemo.auth, FixtureDemo.docs, FixtureDemo.tests].map { $0(id, date).session }
    return (0 ..< count).map { index in
      var row = templates[index % templates.count]
      row.id = "sample-\(index)"
      return row
    }
  }

  func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  func transcript(sessionID _: String, limit: Int) async -> [TranscriptEntry] {
    await reader.transcript(path: path, limit: limit)
  }

  func screen(sessionID _: String) -> ScreenSnapshot? {
    nil
  }

  func send(text _: String, sessionID _: String) throws {
    throw SourceError.notSupported
  }

  func send(key _: TerminalKey, sessionID _: String) throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) throws {
    throw SourceError.notSupported
  }
}
