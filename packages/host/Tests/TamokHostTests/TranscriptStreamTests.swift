import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// A transcript source whose reads can succeed, fail, refuse or hang, for `TranscriptStream` (TAM-179).
actor ScriptedTranscriptSource: SessionSource {
  enum Behaviour {
    case entries([TranscriptEntry])
    case fail
    case notSupported
    case hang([TranscriptEntry])
  }

  nonisolated let id = "scripted"
  private(set) var behaviour: Behaviour
  private(set) var reads = 0
  private var hung: [CheckedContinuation<Void, Never>] = []

  init(_ behaviour: Behaviour) {
    self.behaviour = behaviour
  }

  func set(_ behaviour: Behaviour) {
    self.behaviour = behaviour
  }

  /// Lets every hung read return its entries.
  func release() {
    hung.forEach { $0.resume() }
    hung = []
  }

  func discover() async throws -> [SessionSummary] {
    [SessionSummary(
      id: "s", title: "Session", agent: "claude", source: id, cwd: "/example", state: .idle,
      statusSource: .stateFile, updatedAt: Date(), capabilities: [.readTranscript]
    )]
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { _ in }
  }

  func transcript(sessionID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    reads += 1
    switch behaviour {
    case let .entries(entries): return entries
    case .fail: throw SourceError.commandFailed("fixture")
    case .notSupported: throw SourceError.notSupported
    case let .hang(entries):
      await withCheckedContinuation { hung.append($0) }
      return entries
    }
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

@Suite(.timeLimit(.minutes(5)))
struct TranscriptStreamTests {
  struct Run {
    let source: ScriptedTranscriptSource
    let output: Outbox
    let task: Task<Void, Never>
    let logs: LogLines

    func next() async -> ServerFrame? {
      await output.nextFrame()
    }

    func stop() {
      task.cancel()
      output.finish()
    }
  }

  final class LogLines: Sendable {
    private let lines = Mutex<[String]>([])
    var all: [String] {
      lines.withLock { $0 }
    }

    func append(_ line: String) {
      lines.withLock { $0.append(line) }
    }
  }

  static func entry(_ id: String) -> TranscriptEntry {
    TranscriptEntry(id: id, role: .assistant, text: "text \(id)")
  }

  func start(_ behaviour: ScriptedTranscriptSource.Behaviour, deadline: Duration = .seconds(5)) async -> Run {
    let source = ScriptedTranscriptSource(behaviour)
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let output = Outbox()
    let logs = LogLines()
    let task = Task {
      var stream = TranscriptStream(
        sessionId: "scripted:s", registry: registry, outbox: output, attachments: nil, interval: .milliseconds(10)
      )
      stream.deadline = deadline
      stream.log = { logs.append($0) }
      await stream.run()
    }
    return Run(source: source, output: output, task: task, logs: logs)
  }

  func unavailable(_ frame: ServerFrame?) -> WireErrorCode? {
    guard case let .transcriptUnavailable(value) = frame, value.sessionId == "scripted:s" else { return nil }
    return value.error.code
  }

  func replaced(_ frame: ServerFrame?) -> [String]? {
    guard case let .transcript(id, entries, true) = frame, id == "scripted:s" else { return nil }
    return entries.map(\.id)
  }

  @Test func aSessionWithoutATranscriptIsToldAndPollingContinues() async {
    let run = await start(.notSupported)
    defer { run.stop() }
    #expect(await unavailable(run.next()) == .notSupported)
    await run.source.set(.entries([Self.entry("a")]))
    #expect(await replaced(run.next()) == ["a"])
    #expect(run.logs.all.contains { $0.contains("unavailable kind=notSupported") })
  }

  @Test func repeatedFailuresAreReportedOnceAndRecoverWithAReplace() async {
    let run = await start(.fail)
    defer { run.stop() }
    #expect(await unavailable(run.next()) == .adapterFailed)
    #expect(await run.source.reads >= TranscriptStream.failuresBeforeReport)
    await run.source.set(.entries([Self.entry("a"), Self.entry("b")]))
    #expect(await replaced(run.next()) == ["a", "b"])
    let line = run.logs.all.first { $0.contains("unavailable") } ?? ""
    #expect(line.contains("kind=SourceError"))
    #expect(!line.contains("scripted:s"), "logs carry a hash of the session id, not the id")
  }

  @Test func aReadThatHangsIsReportedAndNotStartedTwice() async {
    let run = await start(.hang([Self.entry("late")]), deadline: .milliseconds(200))
    defer { run.stop() }
    #expect(await unavailable(run.next()) == .adapterFailed)
    try? await Task.sleep(for: .milliseconds(500))
    #expect(await run.source.reads == 1, "the stream waits for the slow read instead of starting another")
    await run.source.set(.entries([Self.entry("late"), Self.entry("new")]))
    await run.source.release()
    // The slow read's own result arrives first; the stream then answers with fresh reads as usual.
    var ids: [String] = []
    while let frame = await run.next() {
      guard case let .transcript(_, entries, _) = frame else { continue }
      ids += entries.map(\.id)
      if ids.contains("new") {
        break
      }
    }
    #expect(ids.contains("late") && ids.contains("new"))
  }

  @Test func appendsFollowTheFirstReplace() async {
    let run = await start(.entries([Self.entry("a")]))
    defer { run.stop() }
    #expect(await replaced(run.next()) == ["a"])
    await run.source.set(.entries([Self.entry("a"), Self.entry("b")]))
    guard case let .transcript(_, entries, replace) = await run.next() else {
      Issue.record("Missing append")
      return
    }
    #expect(!replace && entries.map(\.id) == ["b"])
  }

  @Test func resubscribingDuringAStalledReadUsesOneAdapterCall() async {
    let registry = SessionRegistry()
    let source = ScriptedTranscriptSource(.hang([Self.entry("late")]))
    await registry.register(source)
    await registry.refreshAll()
    for _ in 0 ..< 4 {
      let output = Outbox()
      let task = Task {
        var stream = TranscriptStream(
          sessionId: "scripted:s", registry: registry, outbox: output, attachments: nil, interval: .milliseconds(1)
        )
        stream.deadline = .milliseconds(10)
        await stream.run()
      }
      #expect(await unavailable(output.nextFrame()) == .adapterFailed)
      task.cancel()
      await task.value
      #expect(await source.reads == 1)
    }
    await source.release()
  }
}
