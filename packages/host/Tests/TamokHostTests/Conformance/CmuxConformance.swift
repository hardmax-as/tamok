import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Records cmux requests and answers them from canned replies. Never opens a socket.
final class FakeCmuxTransport: CmuxTransport {
  private let replies: [String: Data]
  private let log = Mutex<[Data]>([])

  init(replies: [String: Data]) {
    self.replies = replies
  }

  func request(_ line: Data, socket _: String) async throws -> Data {
    log.withLock { $0.append(line) }
    let method = Self.parse(line)["method"] as? String ?? ""
    guard let reply = replies[method] ?? replies["*"] else { throw UnixSocketClient.Failure.unavailable }
    return reply
  }

  var requests: [[String: Any]] {
    log.withLock { $0 }.map(Self.parse)
  }

  static func parse(_ line: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: line) as? [String: Any]) ?? [:]
  }
}

/// cmux under the conformance suite, on `system.tree` recorded from cmux 0.65.2 with its socket in
/// `automation` mode (scrubbed; the Codex surface is a copy of the recorded Claude surface with its own id and
/// tty: `Fixtures/real/cmux/tree.json`, docs/versions/2026-11-28-cmux-api.md). Decoding follows what the real
/// app did: `terminal.paste` brackets for programs that asked for it and presses Return unless `submit_key` is
/// `none`; `surface.send_key` gives legacy bytes except CSI u for Ctrl-I and Ctrl-M; `surface.send_text` types
/// the text with LF turned into CR.
enum CmuxConformance {
  static let socket = "/Users/example/.local/state/cmux/cmux.sock"
  static let claudeSurface = "8C099CBB-15C5-4688-8F6E-B0BE72BD6050"
  static let codexSurface = "5E1A3C2B-7D4F-4A8E-9B6C-0F1E2D3C4B5A"
  static let shellSurface = "43948D02-C326-430D-BEC2-EC7F03712247"

  /// cmux starts `login` → bash → `exec -l /bin/zsh` on each surface's tty (recorded).
  static let processes = """
  87573 1 ?? /Applications/cmux.app/Contents/MacOS/cmux
  10034 87573 ttys034 /usr/bin/login -flp example /bin/bash --noprofile --norc -c exec -l /bin/zsh
  20003 10034 ttys034 -/bin/zsh
  10021 87573 ttys021 /usr/bin/login -flp example /bin/bash --noprofile --norc -c exec -l /bin/zsh
  20001 10021 ttys021 -/bin/zsh
  30001 20001 ttys021 claude
  10022 87573 ttys022 /usr/bin/login -flp example /bin/bash --noprofile --norc -c exec -l /bin/zsh
  20002 10022 ttys022 -/bin/zsh
  30002 20002 ttys022 codex
  """

  static func running(screen: String) async throws -> ConformanceWorld {
    try await runningWithTransport(screen: screen).world
  }

  static func runningWithTransport(screen: String) async throws
    -> (world: ConformanceWorld, transport: FakeCmuxTransport)
  {
    let home = try AgentHome.make()
    let ok = JSONTest.data(["id": "x", "ok": true, "result": ["queued": false]])
    let transport = try FakeCmuxTransport(replies: [
      "system.tree": Fixture.data("real/cmux/tree.json"),
      "surface.read_text": JSONTest.data(["id": "x", "ok": true, "result": ["text": screen]]),
      "terminal.paste": ok, "surface.send_key": ok, "surface.send_text": ok,
    ])
    let ttyProcesses = processes
    let plain = PlainTerminalParsers.processes(processes).map { "\($0.pid) \($0.ppid) \($0.command)" }
      .joined(separator: "\n")
    let runner = FakeCommandRunner { request in
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(request.arguments[1].contains("tty") ? ttyProcesses : plain)
      }
      return home.respondCommon(request)
    }
    let states = await home.enricherStates()
    let claude = try #require(states.claude)
    let codex = try #require(states.codex)
    let world = ConformanceWorld(
      source: makeSource(home: home, runner: runner, transport: transport),
      expected: [
        ExpectedSession(
          id: "cmux:\(claudeSurface)", agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: claudeSurface, capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "cmux:\(codexSurface)", agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: codexSurface, capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "cmux:\(shellSurface)", agent: "shell", state: .idle, statusSource: .heuristic,
          target: shellSurface, capabilities: [.readScreen, .sendText, .sendKeys]
        ),
      ],
      received: { received(transport) },
      calls: { transport.requests.map { "cmux \($0["method"] as? String ?? "")" } },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
    return (world, transport)
  }

  /// cmux runs in its default mode: every request gets the plain-text refusal line (recorded).
  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let transport = try FakeCmuxTransport(replies: ["*": Fixture.data("real/cmux/refused.txt")])
    let runner = FakeCommandRunner { home.respondCommon($0) }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner, transport: transport),
      expected: [],
      received: { received(transport) },
      calls: { transport.requests.map { "cmux \($0["method"] as? String ?? "")" } },
      probesWhenNotRunning: ["cmux system.tree"],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(home: AgentHome, runner: FakeCommandRunner, transport: FakeCmuxTransport) -> CmuxSource {
    CmuxSource(
      configuration: .init(socket: socket, enterDelay: .milliseconds(1)),
      transport: transport, runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  static func received(_ transport: FakeCmuxTransport) -> [PtyWrite] {
    transport.requests.compactMap { request -> PtyWrite? in
      let params = request["params"] as? [String: Any] ?? [:]
      let target = params["surface_id"] as? String ?? ""
      switch request["method"] as? String {
      case "terminal.paste":
        let submit = (params["submit_key"] as? String ?? "return") == "none" ? "" : "\r"
        return PtyWrite(target: target, bytes: CanonicalKeys.bracketed(params["text"] as? String ?? "") + submit)
      case "surface.send_text":
        let text = (params["text"] as? String ?? "").replacingOccurrences(of: "\n", with: "\r")
        return PtyWrite(target: target, bytes: text)
      case "surface.send_key":
        return PtyWrite(target: target, bytes: keyBytes(params["key"] as? String ?? ""))
      default:
        return nil
      }
    }
  }

  static let namedKeys: [String: String] = [
    "enter": "\r", "escape": "\u{1B}", "tab": "\t", "shift+tab": "\u{1B}[Z", "backspace": "\u{7F}",
    "up": "\u{1B}[A", "down": "\u{1B}[B", "right": "\u{1B}[C", "left": "\u{1B}[D",
    // What cmux 0.65.2 really sends for these two (recorded), so the adapter must not use them.
    "ctrl+i": "\u{1B}[105;5u", "ctrl+m": "\u{1B}[109;5u",
  ]

  /// cmux 0.65.2 `surface.send_key` names to the bytes the real app wrote (recorded 2026-11-28).
  static func keyBytes(_ name: String) -> String {
    if let bytes = namedKeys[name] {
      return bytes
    }
    if name.hasPrefix("ctrl+"), name.count == 6, let letter = name.unicodeScalars.last, ("a" ... "z").contains(letter) {
      return String(UnicodeScalar(UInt8(letter.value - 0x60)))
    }
    if name == "y" || name == "n" {
      return name
    }
    return "<cmux rejects key \(name)>"
  }
}
