import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ComposerModelSourceTests {
  @Test func sessionStartReportsOnlyItsOwnModel() throws {
    for (kind, expected) in [("SessionStart", "claude-opus-5-5"), ("Stop", nil)] {
      let event = try ClaudeHookEvent.parse(Data("""
      {"session_id":"one","hook_event_name":"\(kind)","model":"claude-opus-5-5"}
      """.utf8))
      #expect(event.sessionStartModel == expected)
    }
  }

  @Test func observationsSupersedeThisSessionsLaunchAndNeverReviveIt() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    var row = try #require(try await host.fixture.discover().first { $0.id == "auth" })
    row.model = nil
    row.agentSessionID = "one"
    await host.fixture.add(row)
    await registry.refreshSource(of: "fixture:auth")
    let started = try #require(await registry.session("fixture:auth"))
    await registry.rememberLaunchModel(.init(model: "opus", effort: "xhigh"), agent: .claude, session: started)
    #expect(await registry.session(started.id)?.model == SessionModel(name: "opus", effort: "xhigh"))

    await registry.recordClaudeStartModel("sonnet", conversation: "other")
    await registry.recompute()
    #expect(await registry.session(started.id)?.model?.name == "opus")
    await registry.recordClaudeStartModel("claude-opus-5-5", conversation: "one")
    await registry.recompute()
    #expect(await registry.session(started.id)?.model?.name == "claude-opus-5-5")
    #expect(await registry.session(started.id)?.model?.effort == nil)

    row.model = .init(name: "claude-sonnet-4-6", effort: "medium", observedAt: Date().addingTimeInterval(1))
    await host.fixture.add(row)
    await registry.refreshSource(of: started.id)
    #expect(await registry.session(started.id)?.model == row.model)
    row.agentSessionID = "two"
    row.model = nil
    await host.fixture.add(row)
    await registry.refreshSource(of: started.id)
    #expect(await registry.session(started.id)?.model == nil)
  }

  @Test func claudeKeepsAnObservationAcrossCompleteToolAppends() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let record = try Fixture.text("real/claude/model-effort.jsonl")
    let file = try temp.write("session.jsonl", record + "\n")
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil, titleTailBytes: 280),
      runner: ProcessCommandRunner()
    )
    let observed = try #require(await enricher.tailSummary(path: file.path).model)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(String(repeating: "{}\n", count: 75).utf8))
    #expect(await enricher.tailSummary(path: file.path).model == observed)
    try handle.write(contentsOf: Data(String(repeating: "{}\n", count: 100).utf8))
    #expect(await enricher.tailSummary(path: file.path).model == nil)
  }

  @Test func rewriteBeforeUnchangedToolRecordsClearsClaudeModel() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let record = try Fixture.text("real/claude/model-effort.jsonl")
    let file = try temp.write("session.jsonl", record + String(repeating: "{}\n", count: 25))
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil, titleTailBytes: 320),
      runner: ProcessCommandRunner()
    )
    let observed = try #require(await enricher.tailSummary(path: file.path).model)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(String(repeating: "{}\n", count: 65).utf8))
    #expect(await enricher.tailSummary(path: file.path).model == observed)
    try handle.seek(toOffset: 0)
    let tool = #"{"type":"tool"}"#
    let replacement = tool.padding(toLength: record.utf8.count - 1, withPad: " ", startingAt: 0) + "\n"
    try handle.write(contentsOf: Data(replacement.utf8))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{}\n".utf8))
    #expect(await enricher.tailSummary(path: file.path).model == nil)
  }

  @Test func replacingClaudeTranscriptInvalidatesCachedModelEvenWithTheSameTimestamp() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let record = try Fixture.text("real/claude/model-effort.jsonl")
    let date = Date(timeIntervalSince1970: 1_796_000_000)
    let file = try temp.write("session.jsonl", record, modified: date)
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil), runner: ProcessCommandRunner()
    )
    let observed = try #require(await enricher.tailSummary(path: file.path).model)
    for length in [record.utf8.count, record.utf8.count + 10] {
      try Data(repeating: 0x20, count: length).write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
      #expect(await enricher.tailSummary(path: file.path).model == nil)
      try Data(record.utf8).write(to: file, options: .atomic)
      #expect(await enricher.tailSummary(path: file.path).model == observed)
    }
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0x20, count: record.utf8.count + 10))
    #expect(await enricher.tailSummary(path: file.path).model == nil)
  }

  @Test func nestedCodexEffortBelongsToTheRecordedModel() {
    func read(_ fields: String) -> SessionModel? {
      CodexParsers.sessionModel(Data("""
      {"type":"turn_context","payload":{"model":"gpt-6-sol",\(fields)}}
      """.utf8))
    }
    let nested = #""collaboration_mode":{"settings":{"model":"gpt-6-sol","reasoning_effort":"xhigh"}}"#
    #expect(read(nested)?.effort == "xhigh")
    #expect(read(#""effort":"low","# + nested)?.effort == "low")
    #expect(read(#""effort":"default","# + nested)?.effort == nil)
    #expect(read(nested.replacingOccurrences(of: "gpt-6-sol", with: "gpt-6-astra"))?.effort == nil)
  }
}
