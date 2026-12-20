import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Records kitty commands and answers them from canned replies. Never opens a socket.
final class FakeKittyTransport: KittyTransport {
  private let replies: [String: Data]
  private let log = Mutex<[Data]>([])

  init(replies: [String: Data]) {
    self.replies = replies
  }

  func send(_ command: Data, socket _: String, reply: Bool) async throws -> Data {
    log.withLock { $0.append(command) }
    let name = Self.parse(command)["cmd"] as? String ?? ""
    // kitty sends no reply to `send-text` (`no_response`), and the transport must not wait for one.
    #expect(reply == (name != "send-text"), "reply flag for \(name)")
    guard let canned = replies[name] else { throw UnixSocketClient.Failure.unavailable }
    return reply ? KittyProtocol.start + canned : Data()
  }

  var commands: [[String: Any]] {
    log.withLock { $0 }.map(Self.parse)
  }

  static func parse(_ command: Data) -> [String: Any] {
    let body = command.dropFirst(KittyProtocol.start.count).dropLast(KittyProtocol.end.count)
    return (try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any]) ?? [:]
  }
}

/// kitty under the conformance suite, on an `ls` reply recorded from kitty 0.51.1 with remote control on
/// (scrubbed, every window's `env` emptied: `Fixtures/real/kitty/ls-reply.json`,
/// docs/versions/2026-11-28-kitty-remote-control.md). Decoding follows what the real app did in
/// `KittyIntegrationTests`: `send-text` with `bracketed_paste: auto` is one bracketed paste for programs that
/// asked for it, and `send-key` names give legacy bytes.
enum KittyConformance {
  static let socket = "/Users/example/.local/state/kitty/sock"

  static let processes = """
  10000 1 /Applications/kitty.app/Contents/MacOS/kitty
  10001 10000 /usr/bin/login -f -l -p example /Applications/kitty.app/Contents/MacOS/kitten run-shell
  20003 10001 -zsh -f
  30001 10000 claude
  30002 10000 codex
  """

  static func running(screen: String) async throws -> ConformanceWorld {
    try await runningWithTransport(screen: screen).world
  }

  static func runningWithTransport(screen: String) async throws
    -> (world: ConformanceWorld, transport: FakeKittyTransport)
  {
    let home = try AgentHome.make()
    let ok = Data(#"{"ok": true}"#.utf8)
    let transport = try FakeKittyTransport(replies: [
      "ls": Fixture.data("real/kitty/ls-reply.json"),
      "get-text": JSONTest.data(["ok": true, "data": screen]),
      "send-text": Data(), "send-key": ok,
    ])
    let runner = FakeCommandRunner { request in
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(processes)
      }
      return home.respondCommon(request)
    }
    let states = await home.enricherStates()
    let claude = try #require(states.claude)
    let codex = try #require(states.codex)
    let world = ConformanceWorld(
      source: makeSource(home: home, runner: runner, transport: transport, sockets: [socket]),
      expected: [
        ExpectedSession(
          id: "kitty:sock:3", agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "id:3", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "kitty:sock:4", agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: "id:4", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "kitty:sock:2", agent: "shell", state: .idle, statusSource: .heuristic,
          target: "id:2", capabilities: [.readScreen, .sendText, .sendKeys]
        ),
      ],
      received: { received(transport) },
      calls: { transport.commands.map { "kitty \($0["cmd"] as? String ?? "")" } },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
    return (world, transport)
  }

  /// kitty runs without remote control (or not at all): there is no socket, so nothing is sent.
  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let transport = FakeKittyTransport(replies: [:])
    let runner = FakeCommandRunner { home.respondCommon($0) }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner, transport: transport, sockets: []),
      expected: [],
      received: { received(transport) },
      calls: { transport.commands.map { "kitty \($0["cmd"] as? String ?? "")" } },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(
    home: AgentHome, runner: FakeCommandRunner, transport: FakeKittyTransport, sockets: [String]
  ) -> KittySource {
    KittySource(
      configuration: .init(sockets: { sockets }, enterDelay: .milliseconds(1)),
      transport: transport, runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  static func received(_ transport: FakeKittyTransport) -> [PtyWrite] {
    transport.commands.compactMap { command -> PtyWrite? in
      let payload = command["payload"] as? [String: Any] ?? [:]
      let target = payload["match"] as? String ?? ""
      switch command["cmd"] as? String {
      case "send-text":
        let data = payload["data"] as? String ?? ""
        let text = data.hasPrefix("base64:")
          ? lossyUTF8(Data(base64Encoded: String(data.dropFirst(7))) ?? Data()) : "<not base64>"
        let bracketed = payload["bracketed_paste"] as? String == "auto"
        return PtyWrite(target: target, bytes: bracketed ? CanonicalKeys.bracketed(text) : text)
      case "send-key":
        let keys = payload["keys"] as? [String] ?? []
        return PtyWrite(target: target, bytes: keys.map(keyBytes).joined())
      default:
        return nil
      }
    }
  }

  static let namedKeys: [String: String] = [
    "enter": "\r", "escape": "\u{1B}", "tab": "\t", "shift+tab": "\u{1B}[Z", "backspace": "\u{7F}",
    "up": "\u{1B}[A", "down": "\u{1B}[B", "right": "\u{1B}[C", "left": "\u{1B}[D",
  ]

  /// kitty 0.51.1 key names to the bytes the real app wrote in legacy keyboard mode (recorded).
  static func keyBytes(_ name: String) -> String {
    if let bytes = namedKeys[name] {
      return bytes
    }
    if name.count == 1, let scalar = name.unicodeScalars.first, ("1" ... "9").contains(scalar) || name == "y"
      || name == "n"
    {
      return name
    }
    if name.hasPrefix("ctrl+"), name.count == 6, let letter = name.unicodeScalars.last, ("a" ... "z").contains(letter) {
      return String(UnicodeScalar(UInt8(letter.value - 0x60)))
    }
    return "<unknown kitty key \(name)>"
  }
}
