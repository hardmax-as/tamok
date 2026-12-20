import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CodexRolloutMatchingTests {
  private let cwd = "/example/shared"
  private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

  private func process(_ pid: Int32, at offset: TimeInterval) -> CodexProcess {
    CodexProcess(pid: pid, cwd: cwd, startedAt: epoch.addingTimeInterval(offset))
  }

  private func rollout(_ id: String, at offset: TimeInterval, modified: TimeInterval) -> CodexEnricher.Rollout {
    .init(
      path: "/fixture/" + id,
      meta: .init(id: id, cwd: cwd + "/", startedAt: epoch.addingTimeInterval(offset)),
      modified: epoch.addingTimeInterval(modified)
    )
  }

  @Test func sixTerminalsInOneFolderKeepTheirThreadsAcrossPolls() {
    let processes = (0 ..< 6).map { process(Int32($0), at: Double($0 * 100)) }
    var rollouts = (0 ..< 6).map { rollout("thread-\($0)", at: Double($0 * 100 + 20), modified: 800) }
    for writer in [5, 2] {
      rollouts[writer].modified = rollouts[writer].modified.addingTimeInterval(2000)
      let rows = CodexEnricher.matchRollouts(processes: processes.reversed(), rollouts: rollouts)
      for pid in 0 ..< 6 {
        #expect(rows[Int32(pid)]?.meta.id == "thread-\(pid)")
      }
    }
  }

  @Test func sharedFolderEnrichmentReadsEachSessionsOwnPreview() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    for (index, name) in ["first", "second"].enumerated() {
      let start = epoch.addingTimeInterval(Double(index * 180 + 10))
      let stamp = start.formatted(.iso8601)
      let meta = JSONTest.line(["type": "session_meta", "payload": ["id": name, "cwd": cwd, "timestamp": stamp]])
      let message = JSONTest.line(["type": "response_item", "timestamp": stamp, "payload": [
        "type": "message", "role": "assistant", "content": [["type": "output_text", "text": name]],
      ]])
      _ = try temp.write(
        "codex/sessions/2027/01/15/rollout-\(name).jsonl", meta + "\n" + message + "\n",
        modified: epoch.addingTimeInterval(Double(1000 - index))
      )
    }
    let index = ["first", "second"].map { JSONTest.line(["id": $0, "thread_name": "Same title"]) }
      .joined(separator: "\n")
    _ = try temp.write("codex/session_index.jsonl", index)
    let enricher = CodexEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "codex")))
    let rows = await enricher.enrich(processes: [process(1, at: 0), process(2, at: 180)])
    #expect(rows[1]?.title == "Same title")
    #expect(rows[2]?.title == "Same title")
    #expect(rows[1]?.agentSessionID == "first")
    #expect(rows[1]?.preview == "first")
    #expect(rows[2]?.agentSessionID == "second")
    #expect(rows[2]?.preview == "second")
  }

  @Test func anExplicitResumeTakesPriorityEvenWhenItsRolloutIsOld() {
    let id = "019d0000-0000-7000-8000-000000000002"
    var resumed = process(1, at: 0)
    resumed.resumedThreadID = CodexProcess.resumeID(in: "/opt/bin/codex --no-daemon resume " + id)
    #expect(resumed.resumedThreadID == id)
    #expect(CodexProcess.resumeID(in: "codex explain resume " + id) == nil)
    let rows = CodexEnricher.matchRollouts(
      processes: [resumed, process(2, at: 10)],
      rollouts: [rollout(id, at: -800, modified: -700), rollout("new", at: 13, modified: 100)]
    )
    #expect(rows[1]?.meta.id == id)
    #expect(rows[2]?.meta.id == "new")
  }

  @Test func competingLaunchesDoNotBorrowATranscript() {
    let a = process(1, at: 0)
    let b = process(2, at: 5)
    let thread = rollout("thread", at: 10, modified: 200)
    #expect(CodexEnricher.matchRollouts(processes: [a, b], rollouts: [thread]).isEmpty)
    let other = rollout("other", at: 15, modified: 500)
    #expect(CodexEnricher.matchRollouts(processes: [a], rollouts: [thread, other]).isEmpty)
  }

  @Test func oneResumedTerminalRetainsTheOnlyFreshThread() {
    let resumed = rollout("resumed", at: -3600, modified: 20)
    let stale = rollout("stale", at: -7200, modified: -120)
    let rows = CodexEnricher.matchRollouts(processes: [process(9, at: 0)], rollouts: [resumed, stale])
    #expect(rows[9]?.meta.id == "resumed")
  }
}
