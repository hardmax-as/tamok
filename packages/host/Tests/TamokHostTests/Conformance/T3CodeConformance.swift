import Foundation
@testable import TamokHost
import TamokProtocol

/// T3 Code under `AdapterConformanceTests` against scrubbed `Fixtures/t3code/`.
enum T3CodeConformance {
  static func world(running: Bool) throws -> ConformanceWorld {
    let runner = FakeCommandRunner { _ in nil }
    let snapshot = try T3CodeParsers.parseSnapshotJSON(Fixture.data("t3code/state.json"))
    let source = T3CodeSource(
      configuration: .init(dataDirectory: nil),
      runner: runner,
      worktrees: WorktreeResolver(runner: runner),
      loader: { running ? snapshot : nil }
    )
    let expected: [ExpectedSession] = running ? [
      ExpectedSession(
        id: "t3code:thr_refactor01",
        agent: "claude",
        state: .needsYou(reason: .permission),
        statusSource: .stateFile,
        target: "thr_refactor01",
        capabilities: [.readTranscript]
      ),
      ExpectedSession(
        id: "t3code:thr_settled02",
        agent: "codex",
        state: .idle,
        statusSource: .stateFile,
        target: "thr_settled02",
        capabilities: []
      ),
    ] : []
    return ConformanceWorld(
      source: source,
      expected: expected,
      received: { [] },
      calls: { [] },
      probesWhenNotRunning: [],
      cleanup: {}
    )
  }
}
