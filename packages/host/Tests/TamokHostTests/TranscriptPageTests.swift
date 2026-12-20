import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// "Load earlier" (TAM-179): pages of older entries, newest first, one frame each, never overlapping, until the
/// start of the transcript or the most the host reads.
@Suite(.timeLimit(.minutes(5)))
struct TranscriptPagingTests {
  static func entries(_ count: Int, text: String = "message") -> [TranscriptEntry] {
    (0 ..< count).map { TranscriptEntry(id: "e\($0)", role: $0.isMultiple(of: 2) ? .user : .assistant, text: text) }
  }

  @Test func olderEntriesAreThoseBeforeTheOldestTheAppHolds() {
    let all = Self.entries(10)
    #expect(TranscriptPaging.older(than: "e4", in: all, wholeFile: true, widest: false)
      == .entries(Array(all.prefix(4)), reachedStart: true))
    #expect(TranscriptPaging.older(than: nil, in: all, wholeFile: false, widest: false)
      == .entries(all, reachedStart: false))
  }

  @Test func aReadThatStartsAtTheOldestEntryWidensUnlessItIsTheWidest() {
    let all = Self.entries(10)
    #expect(TranscriptPaging.older(than: "e0", in: all, wholeFile: false, widest: false) == .widen)
    #expect(TranscriptPaging.older(than: "e0", in: all, wholeFile: false, widest: true)
      == .entries([], reachedStart: true))
    #expect(TranscriptPaging.older(than: "gone", in: all, wholeFile: false, widest: false) == .widen)
    #expect(TranscriptPaging.older(than: "gone", in: all, wholeFile: true, widest: false) == .missing)
  }

  @Test func aPageKeepsTheNewestEntriesThatFitOneFrame() throws {
    let older = Self.entries(300, text: String(repeating: "å", count: 2000))
    let page = try TranscriptPaging.page(
      requestId: "r",
      sessionId: "s",
      before: "e300",
      older: older,
      reachedStart: true
    )
    #expect(!page.entries.isEmpty && page.entries.count < 300)
    #expect(page.entries.last?.id == "e299")
    #expect(page.entries == Array(older.suffix(page.entries.count)))
    #expect(page.hasEarlier)
    let size = try #require(ClientConnection.encode(.transcriptPage(page))).utf8.count
    #expect(size <= WireLimits.maxFrameBytes)
  }

  @Test func aPageHoldsAtMostAHundredEntries() throws {
    let page = try TranscriptPaging.page(
      requestId: "r", sessionId: "s", before: nil, older: Self.entries(150), reachedStart: true
    )
    #expect(page.entries.count == TranscriptPaging.maxEntries)
    #expect(page.hasEarlier)
    let last = try TranscriptPaging.page(
      requestId: "r", sessionId: "s", before: "e50", older: Self.entries(50), reachedStart: true
    )
    #expect(last.entries.count == 50 && !last.hasEarlier)
  }

  @Test(arguments: [true, false])
  func fallbackCursorSurvivesWiderTailAndAppend(codex: Bool) async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let row = codex
      ? #"{"type":"response_item","payload":{"type":"message","role":"user","content":"repeat"}}"#
      : #"{"type":"user","message":{"content":"repeat"}}"#
    let line = row + "\n"
    let file = try temp.write("cursor.jsonl", String(repeating: line, count: 12))
    let claudeReader = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil), runner: FakeCommandRunner { _ in .ok("") }
    )
    let codexReader = CodexEnricher()
    func read(budget: Int) async -> [TranscriptEntry] {
      await TranscriptReading.$tailBytes.withValue(budget) {
        if codex {
          return await codexReader.transcript(path: file.path, limit: 20)
        }
        return await claudeReader.transcript(path: file.path, limit: 20)
      }
    }
    let live = await read(budget: 4 * line.utf8.count + 1)
    let cursor = try #require(live.first?.id)
    let writer = try FileHandle(forWritingTo: file)
    try writer.seekToEnd()
    try writer.write(contentsOf: Data(line.utf8))
    try writer.close()
    let full = await read(budget: 4096)
    #expect(full.count == 13 && Set(full.map(\.id)).count == 13)
    let older = TranscriptPaging.older(than: cursor, in: full, wholeFile: true, widest: false)
    guard case let .entries(entries, _) = older else {
      Issue.record("Cursor disappeared on append")
      return
    }
    #expect((entries + live).map(\.id) == full.dropLast().map(\.id))
  }

  @Test func finalEnrichedEntryRespectsWireCap() throws {
    var entry = TranscriptEntry(
      id: "last",
      role: .assistant,
      text: String(repeating: "a", count: WireLimits.maxFrameBytes)
    )
    entry.fileSizes = ["/project/file": 10]
    let page = TranscriptPage(requestId: "r", sessionId: "s", before: "new", entries: [entry], hasEarlier: true)
    let final = try ClientConnection.fitted(page)
    #expect(final.entries.map(\.id) == ["last"])
    #expect(TranscriptFrameBudget.encodedSize(ServerFrame.transcriptPage(final)) <= WireLimits.maxFrameBytes)
  }

  @Test func pageReadsRemainBoundedAcrossSessionsAndRetries() {
    let reads = TranscriptPageReads()
    for index in 0 ..< TranscriptPageReads.limit {
      #expect(reads.begin(String(index)))
    }
    #expect(!reads.begin("0"))
    #expect(!reads.begin("extra"))
    reads.end("0")
    #expect(!reads.begin("1"))
    #expect(reads.begin("extra"))
  }

  @Test func pagesWalkBackToTheStartWithoutOverlap() async throws {
    let source = FixtureSource(id: "fixture")
    let row = SessionSummary(
      id: "long", title: "Long", agent: "claude", source: "fixture", cwd: nil, state: .idle,
      statusSource: .stateFile, updatedAt: Date(), capabilities: [.readTranscript]
    )
    await source.add(row, transcript: (0 ..< 450).map { (.assistant, "message \($0)") })
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    #expect(await registry.session("fixture:long")?.capabilities.contains(.readTranscriptPages) == true)

    var held = try await registry.transcript(sessionID: "fixture:long", limit: ClientConnection.transcriptLimit)
    var pages = 0
    while true {
      let page = try await registry.transcriptPage(sessionID: "fixture:long", before: held.first?.id, requestId: "r")
      #expect(Set(page.entries.map(\.id)).isDisjoint(with: held.map(\.id)), "pages never overlap")
      held = page.entries + held
      pages += 1
      guard page.hasEarlier, pages < 10 else { break }
    }
    #expect(held.count == 450)
    #expect(held.map(\.text) == (0 ..< 450).map { "message \($0)" })
    #expect(pages == 3)
  }
}

/// Paging a real Claude transcript file past the subscription's 4 MiB tail, through a source that reads with the
/// host's Claude reader.
actor ClaudeFileSource: SessionSource {
  nonisolated let id = "file"
  let path: String
  let enricher: ClaudeCodeEnricher

  init(path: String, enricher: ClaudeCodeEnricher) {
    self.path = path
    self.enricher = enricher
  }

  func discover() async throws -> [SessionSummary] {
    [SessionSummary(
      id: "s", title: "Long", agent: "claude", source: id, cwd: nil, state: .idle, statusSource: .stateFile,
      updatedAt: Date(), capabilities: [.readTranscript]
    )]
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { _ in }
  }

  func transcript(sessionID _: String, limit: Int) async throws -> [TranscriptEntry] {
    await enricher.transcript(path: path, limit: limit)
  }

  func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    nil
  }

  func send(text _: String, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}

extension LongTranscriptTests {
  @Test func earlierPagesReachPastTheSubscriptionTail() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let file = temp.url.appending(path: "long.jsonl")
    _ = try Self.writeTranscript(to: file)
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil),
      runner: FakeCommandRunner { _ in .ok("") }
    )
    let registry = SessionRegistry()
    await registry.register(ClaudeFileSource(path: file.path, enricher: enricher))
    await registry.refreshAll()
    let live = try await registry.transcript(sessionID: "file:s", limit: ClientConnection.transcriptLimit)
    let oldest = try #require(live.first)
    let page = try await registry.transcriptPage(sessionID: "file:s", before: oldest.id, requestId: "r")
    #expect(!page.entries.isEmpty, "the 4 MiB tail is not the whole file, so a wider read finds older turns")
    #expect(page.hasEarlier)
    #expect(Set(page.entries.map(\.id)).isDisjoint(with: live.map(\.id)))
    #expect(try #require(ClientConnection.encode(.transcriptPage(page))).utf8.count <= WireLimits.maxFrameBytes)
    let next = try await registry.transcriptPage(sessionID: "file:s", before: page.entries.first?.id, requestId: "r2")
    #expect(Set(next.entries.map(\.id)).isDisjoint(with: page.entries.map(\.id) + live.map(\.id)))
  }
}

/// `readTranscriptPage` end to end against a real server and the fixture demo: a page, then one `writeResult`.
@Suite(.timeLimit(.minutes(1)))
struct TranscriptPageHostTests {
  @Test func disconnectDoesNotReleaseAStalledAdapterRead() async throws {
    let host = try await TestHost.start()
    let source = ScriptedTranscriptSource(.hang([]))
    defer { Task { await source.release(); await host.stop() } }
    let registry = host.runtime.server.registry
    await registry.register(source)
    await registry.refreshAll()
    let device = try await host.pairDevice()
    let first = host.connect(token: device.token)
    try await first.hello(deviceId: device.deviceId)
    try await first.send(.readTranscriptPage(requestId: "first", sessionId: "scripted:s", before: nil))
    try await eventually { await source.reads == 1 }
    first.close()
    let retry = host.connect(token: device.token)
    defer { retry.close() }
    try await retry.hello(deviceId: device.deviceId)
    try await retry.send(.readTranscriptPage(requestId: "retry", sessionId: "scripted:s", before: nil))
    let replies = try await retry.receive { $0.contains { $0.writeResult("retry") != nil } }
    let error = replies.compactMap { $0.writeResult("retry") }.first
    #expect(error??.code == .rateLimited)
    #expect(await source.reads == 1)
  }

  @Test func aPageArrivesBeforeItsResultAndAnUnknownEntryIsRefused() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    guard case let .snapshot(_, sessions) = try await client.receive() else {
      Issue.record("expected a snapshot")
      return
    }
    #expect(sessions.first { $0.id == "fixture:auth" }?.capabilities.contains(.readTranscriptPages) == true)

    try await client.send(.readTranscriptPage(requestId: "page-1", sessionId: "fixture:auth", before: nil))
    let frames = try await client.receive { $0.contains { $0.writeResult("page-1") != nil } }
    let pageIndex = try #require(frames.firstIndex {
      if case .transcriptPage = $0 {
        true
      } else {
        false
      }
    })
    let resultIndex = try #require(frames.firstIndex { $0.writeResult("page-1") != nil })
    #expect(pageIndex < resultIndex)
    #expect(frames[resultIndex].writeResult("page-1") == .some(nil))
    guard case let .transcriptPage(page) = frames[pageIndex] else { return }
    #expect(page.requestId == "page-1" && !page.entries.isEmpty && !page.hasEarlier)

    try await client.send(.readTranscriptPage(requestId: "page-2", sessionId: "fixture:auth", before: "no-such-entry"))
    let refused = try await client.receive { $0.contains { $0.writeResult("page-2") != nil } }
    let error = refused.compactMap { $0.writeResult("page-2") }.first
    #expect(error??.code == .notSupported)
  }
}
