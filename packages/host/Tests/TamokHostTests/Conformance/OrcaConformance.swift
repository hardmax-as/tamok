import Foundation
@testable import TamokHost

enum OrcaConformance {
  static func world(running: Bool, screen: String) throws -> ConformanceWorld {
    let directory = try TempDirectory()
    let listing = try CommandResult(status: 0, stdout: Fixture.data("synthetic/orca/active.json"))
    let handle = "term_22222222-2222-4222-8222-222222222222"
    let capture = try JSONSerialization.data(withJSONObject: [
      "ok": true, "result": ["terminal": ["handle": handle, "source": "screen", "truncated": false, "tail": [screen]]],
    ])
    let runner = FakeCommandRunner { request in
      switch request.arguments.prefix(2) {
      case ["worktree", "ps"]: listing
      case ["terminal", "read"]: CommandResult(status: 0, stdout: capture)
      default: nil
      }
    }
    let source = OrcaSource(
      runner: runner, identities: directory.url.appending(path: "links.db"),
      claude: ClaudeCodeEnricher(runner: runner), codex: CodexEnricher(), isRunning: { running }
    )
    let expected = ExpectedSession(
      id: "orca:95e4524e14b2bccc1aa9d98b8e7250558edef45726546e8899060365ecd47826",
      agent: "claude", state: .done, statusSource: .stateFile, target: handle, capabilities: [.readScreen]
    )
    return ConformanceWorld(
      source: source, expected: running ? [expected] : [],
      received: { runner.requests.filter { $0.arguments.contains("send") }.map { _ in PtyWrite(
        target: handle,
        bytes: "?"
      ) } },
      calls: { runner.requests.map { $0.arguments.prefix(2).joined(separator: " ") } },
      probesWhenNotRunning: [], cleanup: { directory.cleanup() }
    )
  }
}
