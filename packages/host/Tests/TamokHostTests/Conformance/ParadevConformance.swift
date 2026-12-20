import Foundation
@testable import TamokHost
import TamokProtocol

/// Paradev (formerly Superset) under `AdapterConformanceTests` against scrubbed `Fixtures/paradev/`.
enum ParadevConformance {
  static func world(running: Bool) throws -> ConformanceWorld {
    let runner = FakeCommandRunner { _ in nil }
    let appState = try ParadevParsers.parseAppState(Fixture.data("paradev/app-state.json"))
    let workspaces = try ParadevParsers.parseSnapshotJSON(
      Fixture.data("paradev/workspaces.json"),
      hints: appState.workspaceHints
    )
    let snapshot = ParadevSource.Snapshot(workspaces: workspaces, appState: appState)
    let source = ParadevSource(
      configuration: .init(homeDirectory: nil),
      runner: runner,
      worktrees: WorktreeResolver(runner: runner),
      loader: { running ? snapshot : nil }
    )
    let expected: [ExpectedSession] = running ? [
      ExpectedSession(
        id: "paradev:ws_auth01",
        agent: "claude",
        state: .working,
        statusSource: .stateFile,
        target: "ws_auth01",
        capabilities: []
      ),
      ExpectedSession(
        id: "paradev:ws_docs02",
        agent: "codex",
        state: .done,
        statusSource: .stateFile,
        target: "ws_docs02",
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
