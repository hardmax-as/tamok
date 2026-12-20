import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct KittyProtocolTests {
  @Test func commandsAreFramedJSONWithAnOldEnoughVersion() {
    let command = KittyProtocol.command("send-key", payload: ["keys": ["enter"]])
    #expect(command.starts(with: Data("\u{1B}P@kitty-cmd{".utf8)))
    #expect(command.suffix(2) == Data("\u{1B}\\".utf8))
    let object = FakeKittyTransport.parse(command)
    #expect(object["cmd"] as? String == "send-key")
    #expect(object["version"] as? [Int] == [0, 14, 2])
    #expect(object["no_response"] == nil)
    let text = FakeKittyTransport.parse(KittyProtocol.command("send-text", payload: [:], reply: false))
    #expect(text["no_response"] as? Bool == true)
  }

  @Test func windowsFromTheRecordedListAndNothingFromTheEnvironment() throws {
    let reply = try Fixture.data("real/kitty/ls-reply.json")
    let text = try #require(try KittyProtocol.data(fromReply: reply))
    let windows = KittyProtocol.windows(text)
    #expect(windows.map(\.id) == [2, 3, 4])
    #expect(windows.map(\.pid) == [20003, 30001, 30002])
    #expect(windows[1].cwd == AgentHome.claudeCwd)
    #expect(windows[0].columns == 91 && windows[0].lines == 15)
  }

  /// `ls` carries every window's environment; a secret in it must not reach anything Tamok reports.
  @Test func aSecretInTheWindowEnvironmentNeverReachesASession() async throws {
    let secret = "sk-ant-DO-NOT-LEAK-0123456789"
    let osWindows: [[String: Any]] = [["id": 1, "tabs": [["id": 1, "windows": [[
      "id": 7, "pid": 20003, "title": "zsh", "cwd": AgentHome.shellCwd, "env": ["API_KEY": secret],
    ]]]]]]
    let ls = String(bytes: JSONTest.data(osWindows), encoding: .utf8) ?? ""
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let transport = FakeKittyTransport(replies: ["ls": JSONTest.data(["ok": true, "data": ls])])
    let runner = FakeCommandRunner { request in
      request.executable == "/bin/ps" ? .ok("20003 1 -zsh\n") : home.respondCommon(request)
    }
    let source = KittyConformance.makeSource(home: home, runner: runner, transport: transport, sockets: ["/s"])
    let sessions = try await source.discover()
    #expect(sessions.count == 1)
    let encoded = try String(bytes: WireCoding.wireEncoder().encode(sessions), encoding: .utf8) ?? ""
    #expect(!encoded.contains(secret))
  }

  /// In password mode kitty refuses a command without a password (it asks the user only for an unknown
  /// password, and Tamok sends none): no sessions, no error.
  @Test func aRefusedSocketListsNothing() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let refused = Data(#"{"ok": false, "error": "Remote control is disabled"}"#.utf8)
    let transport = FakeKittyTransport(replies: ["ls": refused])
    let runner = FakeCommandRunner { home.respondCommon($0) }
    let source = KittyConformance.makeSource(home: home, runner: runner, transport: transport, sockets: ["/s"])
    #expect(try await source.discover().isEmpty)
    #expect(throws: KittyError.refused("No matching windows for expression: id:99")) {
      try KittyProtocol.data(fromReply: Fixture.data("real/kitty/error-reply.json"))
    }
  }

  @Test func longTextIsSplitAtCharacterBoundaries() {
    let text = String(repeating: "✳", count: 20000) // 60 000 bytes
    let chunks = KittyProtocol.chunks(text)
    #expect(chunks.count == 2)
    #expect(chunks.allSatisfy { $0.utf8.count <= KittyProtocol.maxTextChunk })
    #expect(chunks.joined() == text)
    #expect(KittyProtocol.chunks("short") == ["short"])
  }

  @Test func keyNames() {
    #expect(KittyProtocol.keyName(.shiftTab) == "shift+tab")
    #expect(KittyProtocol.keyName(.ctrlC) == "ctrl+c")
    #expect(KittyProtocol.keyName(.seven) == "7")
  }

  /// Sockets come from the kitty processes' open Unix sockets; a path that does not listen is dropped.
  @Test func socketsFromPsAndLsof() async {
    let runner = FakeCommandRunner { request in
      switch request.executable {
      case "/bin/ps": .ok("10000 /Applications/kitty.app/Contents/MacOS/kitty\n10005 /bin/zsh\n")
      case "/usr/sbin/lsof": .ok("p10000\nn->0x1234\nn/tmp/no-such-kitty-socket\n")
      default: nil
      }
    }
    let found = await KittyProtocol.sockets(runner: runner)
    #expect(found.kittyRunning && found.sockets.isEmpty)
    let lsof = runner.requests.first { $0.executable == "/usr/sbin/lsof" }
    #expect(lsof?.arguments == ["-a", "-U", "-p", "10000", "-Fn"])
    let none = await KittyProtocol.sockets(runner: FakeCommandRunner { _ in .ok("10005 /bin/zsh\n") })
    #expect(!none.kittyRunning)
  }
}
