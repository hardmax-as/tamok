import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// herdr under the conformance suite. Replies follow the protocol-22 schema
/// (docs/versions/2026-11-27-herdr-socket-api.md). Decoding what reached the pane follows herdr 0.9.5's
/// source (docs/versions/2026-11-28-herdr-keys-and-paste.md): `agent.prompt` writes the text as a bracketed
/// paste plus Enter, `pane.send_text` the text as a bracketed paste, `pane.send_keys` each key's legacy
/// bytes. The panes are agent TUIs and a shell, which all turn bracketed paste on.
enum HerdrConformance {
  static func paneList() -> Data {
    let panes: [[String: Any]] = [
      [
        "pane_id": "w1:p1", "terminal_id": "t1", "workspace_id": "w1", "tab_id": "w1:t1", "focused": true,
        // herdr's own guess (screen detection) says idle; Claude's state file says busy and wins.
        "agent_status": "idle", "revision": 3, "agent": "claude", "cwd": "/Users/example/claude-repo",
        "foreground_cwd": AgentHome.claudeCwd, "title": "Fix the login bug",
        "agent_session": ["source": "herdr:claude", "agent": "claude", "kind": "id", "value": AgentHome.sessionID],
      ],
      [
        "pane_id": "w1:p2", "terminal_id": "t2", "workspace_id": "w1", "tab_id": "w1:t1", "focused": false,
        "agent_status": "working", "revision": 2, "agent": "codex", "cwd": AgentHome.codexCwd,
        "agent_session": ["source": "herdr:codex", "agent": "codex", "kind": "id", "value": AgentHome.threadID],
      ],
      [
        "pane_id": "w2:p1", "terminal_id": "t3", "workspace_id": "w2", "tab_id": "w2:t1", "focused": false,
        "agent_status": "unknown", "revision": 1, "agent": NSNull(), "cwd": AgentHome.shellCwd,
      ],
    ]
    return JSONTest.data(["id": "x", "result": ["type": "pane_list", "panes": panes]])
  }

  static func agentList() -> Data {
    // Codex runs with herdr's official integration (no screen detection); Claude does not.
    let agents: [[String: Any]] = [
      [
        "pane_id": "w1:p1",
        "terminal_id": "t1",
        "workspace_id": "w1",
        "tab_id": "w1:t1",
        "focused": true,
        "agent_status": "idle",
        "revision": 3,
        "agent": "claude",
        "screen_detection_skipped": false,
      ],
      [
        "pane_id": "w1:p2",
        "terminal_id": "t2",
        "workspace_id": "w1",
        "tab_id": "w1:t1",
        "focused": false,
        "agent_status": "working",
        "revision": 2,
        "agent": "codex",
        "screen_detection_skipped": true,
      ],
    ]
    return JSONTest.data(["id": "x", "result": ["type": "agent_list", "agents": agents]])
  }

  static func running(screen: String) async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let ok = Data(#"{"id":"x","result":{"type":"ok"}}"#.utf8)
    let read = JSONTest.data(["id": "x", "result": ["type": "pane_read", "read": [
      "pane_id": "w1:p1", "source": "visible", "format": "ansi", "text": screen, "revision": 3, "truncated": false,
    ]]])
    let transport = FakeHerdrTransport(replies: [
      "pane.list": paneList(), "agent.list": agentList(), "pane.read": read,
      "agent.prompt": ok, "pane.send_text": ok, "pane.send_keys": ok,
    ])
    let runner = FakeCommandRunner { home.respondCommon($0) }
    let source = HerdrSource(
      transport: transport, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner), enterDelay: .milliseconds(1)
    )
    let claude = try #require(await home.enricherStates().claude)
    return ConformanceWorld(
      source: source,
      expected: [
        ExpectedSession(
          id: "herdr:w1:p1", agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "w1:p1", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "herdr:w1:p2", agent: "codex", state: .working, statusSource: .programStatus,
          target: "w1:p2", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "herdr:w2:p1", agent: "shell", state: .idle, statusSource: .heuristic,
          target: "w2:p1", capabilities: [.readScreen, .sendText, .sendKeys]
        ),
      ],
      received: { received(transport) },
      calls: { transport.methods.map { "herdr \($0)" } },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
  }

  /// No socket: herdr is installed but no server runs. Nothing may be sent (a bare `herdr` starts the TUI).
  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let transport = FakeHerdrTransport(available: false, replies: [:])
    let runner = FakeCommandRunner { home.respondCommon($0) }
    let source = HerdrSource(transport: transport, claude: home.claude(runner: runner), codex: home.codex())
    return ConformanceWorld(
      source: source,
      expected: [],
      received: { received(transport) },
      calls: { transport.methods.map { "herdr \($0)" } },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
  }

  static func received(_ transport: FakeHerdrTransport) -> [PtyWrite] {
    transport.sent.compactMap { request -> PtyWrite? in
      let params = request["params"] as? [String: Any] ?? [:]
      switch request["method"] as? String {
      case "agent.prompt":
        return PtyWrite(
          target: params["target"] as? String ?? "",
          bytes: CanonicalKeys.bracketed(params["text"] as? String ?? "") + "\r"
        )
      case "pane.send_text":
        return PtyWrite(
          target: params["pane_id"] as? String ?? "",
          bytes: CanonicalKeys.bracketed(params["text"] as? String ?? "")
        )
      case "pane.send_keys":
        let keys = params["keys"] as? [String] ?? []
        return PtyWrite(target: params["pane_id"] as? String ?? "", bytes: keys.map(keyBytes).joined())
      default:
        return nil
      }
    }
  }

  static let namedKeys: [String: String] = [
    "enter": "\r", "esc": "\u{1B}", "tab": "\t", "shift+tab": "\u{1B}[Z", "backspace": "\u{7F}",
    "up": "\u{1B}[A", "down": "\u{1B}[B", "right": "\u{1B}[C", "left": "\u{1B}[D",
  ]

  /// herdr 0.9.5 `parse_key_combo` + legacy encoding, for the names Tamok sends.
  static func keyBytes(_ name: String) -> String {
    if let bytes = namedKeys[name] {
      return bytes
    }
    if name.hasPrefix("ctrl+"), name.count == 6, let letter = name.unicodeScalars.last, ("a" ... "z").contains(letter) {
      return String(UnicodeScalar(UInt8(letter.value - 0x60)))
    }
    if name.count == 1, name.unicodeScalars.allSatisfy(\.isASCII), name != "+" {
      return name
    }
    return "<unknown herdr key \(name)>"
  }
}
