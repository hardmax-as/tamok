import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct StartAdapterTests {
  static let brief = "--flag\n'\"; $(echo unsafe) `id` 🌲\n"

  @Test func supacodeIdentifiersPreserveUnreservedCharacters() {
    #expect(SupaCodeStart.identifier("/tmp/my-repo/.trees/a_b~c") == "%2Ftmp%2Fmy-repo%2F.trees%2Fa_b~c%2F")
  }

  @Test(arguments: ["tmux", "zellij", "wezterm", "zmx"])
  func cliAdaptersStartNewTerminals(_ kind: String) async throws {
    let runner = FakeCommandRunner { request in
      if request.arguments == ["list-sessions", "-n"] {
        return .ok("test [Created 1s ago]\n")
      }
      if request.arguments.contains("new-window") {
        return .ok("%7\n")
      }
      if request.arguments.contains("new-pane") {
        return .ok("terminal_7\n")
      }
      if request.arguments.contains("spawn") {
        return .ok("7\n")
      }
      return .ok("")
    }
    let (source, target) = Self.cliSource(kind, runner: runner)
    // Zellij refuses a brief (StartBriefTests); every other adapter starts with one it never passes on.
    let launch = try AgentLaunch(cwd: "/tmp/with spaces", agent: .codex, brief: kind == "zellij" ? "" : Self.brief)
    let id = try await source.start(launch, targetId: target)
    #expect(!id.isEmpty)
    let calls = runner.requests
    #expect(!calls.contains { $0.arguments.contains { $0.contains("unsafe") } })
    if kind == "zmx" {
      let tab = try #require(calls.first { $0.arguments.starts(with: ["tab", "new"]) })
      #expect(tab.arguments.contains(SupaCodeStart.identifier(launch.cwd)))
      #expect(!tab.arguments.joined().contains(Self.brief))
      try Self.removeLauncher(in: tab.arguments)
    } else {
      let spawn = try #require(calls.last)
      #expect(spawn.arguments.suffix(launch.argv.count) == launch.argv[...])
      #expect(spawn.arguments.contains(launch.cwd))
      #expect(!spawn.arguments.contains("send-keys") && !spawn.arguments.contains("send-text"))
      if kind == "wezterm" {
        #expect(spawn.arguments.contains("--new-window"))
        #expect(spawn.arguments.contains("--domain-name") && spawn.arguments.contains("local"))
      }
    }
  }

  @Test func foreignTerminalTargetsAreRefusedBeforeMutation() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let (source, _) = Self.cliSource("tmux", runner: runner)
    await #expect(throws: WireError.self) {
      try await source.start(AgentLaunch(cwd: "/tmp", agent: .claude, brief: "x"), targetId: "/user/socket")
    }
    #expect(runner.requests.isEmpty)
  }

  @Test func hookOnlyTerminalsClearlyRefuseStarts() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let source = PlainTerminalSource(
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    #expect(try await source.startTargets(path: "/tmp").isEmpty)
    do {
      _ = try await source.start(AgentLaunch(cwd: "/tmp", agent: .claude, brief: "go"), targetId: "terminal")
      Issue.record("Hook-only terminals must refuse starts")
    } catch let error as WireError {
      #expect(error.code == .notSupported && error.message.contains("cannot start"))
    }
    #expect(runner.requests.isEmpty)
  }

  @Test func socketAdaptersCreateThenAddressOnlyTheirNewPane() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let transport = StartSocketFake()
    let launch = try AgentLaunch(cwd: "/tmp", agent: .claude, brief: Self.brief)
    let kitty = KittySource(
      configuration: .init(sockets: { ["/kitty"] }),
      transport: transport,
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    #expect(try await kitty.start(launch, targetId: "/kitty") == "kitty:kitty:7")
    let kittyJSON = try #require(JSONTest
      .object(transport.calls[0].dropFirst(KittyProtocol.start.count).dropLast(KittyProtocol.end.count)))
    let payload = try #require(kittyJSON["payload"] as? [String: Any])
    #expect(payload["args"] as? [String] == launch.argv)
    let cmux = CmuxSource(
      configuration: .init(socket: "/cmux"),
      transport: transport,
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    #expect(try await cmux.start(launch, targetId: "/cmux") == "cmux:22222222-2222-4222-8222-222222222222")
    let herdr = HerdrSource(transport: transport, enterDelay: .zero)
    #expect(try await herdr.start(launch, targetId: "herdr") == "herdr:new-pane")
    for data in transport.calls.dropFirst() {
      let object = try #require(JSONTest.object(data))
      let params = object["params"] as? [String: Any] ?? [:]
      if let pane = params["pane_id"] as? String {
        #expect(pane == "new-pane")
      }
      for key in ["command", "text"] {
        if let command = params[key] as? String {
          #expect(!command.contains(Self.brief))
          try Self.removeLauncher(in: [command])
        }
      }
    }
  }

  static func cliSource(_ kind: String, runner: any CommandRunner) -> (any SessionSource, String) {
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let trees = WorktreeResolver(runner: runner)
    switch kind {
    case "tmux": return (TmuxSource(
        configuration: .init(tmuxPath: "/tmux", sockets: { ["/tmp/socket"] }),
        runner: runner,
        claude: claude,
        codex: codex,
        worktrees: trees
      ), "/tmp/socket")
    case "zellij": return (ZellijSource(
        configuration: .init(zellijPath: "/zellij"),
        runner: runner,
        claude: claude,
        codex: codex,
        worktrees: trees
      ), "test")
    case "wezterm": return (
        WezTermSource(
          configuration: .init(weztermPath: "/wezterm", sockets: { ["/tmp/socket"] }),
          runner: runner,
          claude: claude,
          codex: codex,
          worktrees: trees
        ),
        "/tmp/socket"
      )
    default: return (ZmxSource(
        configuration: .init(zmxPath: "/zmx", supacodePath: "/supacode"),
        runner: runner,
        claude: claude,
        codex: codex,
        worktrees: trees
      ), "supacode")
    }
  }

  private static func removeLauncher(in arguments: [String]) throws {
    for argument in arguments where argument.hasPrefix(" /bin/sh '") {
      let script = String(argument.dropFirst(" /bin/sh '".count).dropLast())
      let directory = URL(fileURLWithPath: script).deletingLastPathComponent()
      #expect(directory.lastPathComponent.hasPrefix("tamok-start-"))
      if FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.removeItem(at: directory)
      }
    }
  }
}

final class StartSocketFake: KittyTransport, CmuxTransport, HerdrTransport {
  private let recorded = Mutex<[Data]>([])
  var calls: [Data] {
    recorded.withLock { $0 }
  }

  func isAvailable() -> Bool {
    true
  }

  func send(_ command: Data, socket _: String, reply _: Bool) async throws -> Data {
    recorded.withLock { $0.append(command) }
    return Data(#"{"ok":true,"data":"7"}"#.utf8)
  }

  func request(_ line: Data, socket _: String) async throws -> Data {
    recorded.withLock { $0.append(line) }
    return Data(#"{"ok":true,"result":{"surface_id":"22222222-2222-4222-8222-222222222222"}}"#.utf8)
  }

  func request(_ line: Data) async throws -> Data {
    recorded.withLock { $0.append(line) }
    return Data(#"{"result":{"root_pane":{"pane_id":"new-pane"}}}"#.utf8)
  }
}
