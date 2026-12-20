import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Both zmx adapters use a scrubbed session list, a synthetic process tree and a recording terminal transport.
enum ZmxConformance {
  static let zmx = "/fake/zmx"

  static let list = """
  name=supa-claude\tpid=10001\tclients=1\tcreated=1795800000\tcwd=/Users/example/claude-repo\tcmd=login
  name=supa-codex\tpid=10002\tclients=1\tcreated=1795800000\tcwd=/Users/example/codex-repo\tcmd=login
  name=plain\tpid=10003\tclients=0\tcreated=1795800000\tcwd=/Users/example/plain\ttitle=notes
  """

  static let processes = """
  10001 1 /usr/bin/login -flp example /bin/zsh
  20001 10001 -zsh
  30001 20001 claude
  10002 1 /usr/bin/login -flp example /bin/zsh
  20002 10002 -zsh
  30002 20002 codex
  10003 1 /usr/bin/login -flp example /bin/zsh
  20003 10003 -zsh
  """

  private static func sessionList(_ abi: ZmxInstallation.ABI) throws -> String {
    // Add the two synthetic agent trees to the scrubbed 1.0.2 shell row.
    try abi == .packed081 ? list : list.split(separator: "\n").prefix(2).joined(separator: "\n")
      + "\n" + Fixture.text("real/zmx/1.0.2/ls.txt")
  }

  static func running(screen: String, abi: ZmxInstallation.ABI = .packed081) async throws -> ConformanceWorld {
    try await running(screen: screen, transport: ZmxFixtureTransport(abi: abi))
  }

  /// A world whose peers are `transport`'s, speaking its wire format (0.8.1 or 1.x).
  static func running(screen: String, transport: ZmxFixtureTransport) async throws -> ConformanceWorld {
    let abi = transport.abi
    let version = abi == .packed081 ? "0.8.1" : "1.0.2"
    let listing = try sessionList(abi)
    let home = try AgentHome.make()
    let runner = FakeCommandRunner { request in
      if request.executable == zmx {
        switch request.arguments.first {
        case "version": return .ok("zmx\t\t\(version)\nsocket_dir\t/fixture")
        case "ls": return .ok(listing)
        case "history": return .ok(screen)
        case "send": return .ok("")
        default: return nil
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(processes)
      }
      return home.respondCommon(request)
    }
    let source = makeSource(home: home, runner: runner, transport: transport)
    let ids = try await source.discover().map(\.id)
    try #require(ids.count == 3)
    let states = await home.enricherStates()
    let claude = try #require(states.claude)
    let codex = try #require(states.codex)
    return ConformanceWorld(
      source: source,
      expected: [
        ExpectedSession(
          id: ids[0], agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "supa-claude", capabilities: [
            .readTerminalHistory, .readScreen, .sendText, .sendKeys, .readTranscript, .liveDraft,
          ]
        ),
        ExpectedSession(
          id: ids[1], agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: "supa-codex", capabilities: [
            .readTerminalHistory, .readScreen, .sendText, .sendKeys, .readTranscript, .liveDraft,
          ]
        ),
        ExpectedSession(
          id: ids[2], agent: "shell", state: .idle, statusSource: .heuristic,
          target: "plain", capabilities: [.readTerminalHistory, .readScreen, .sendText, .sendKeys]
        ),
      ],
      received: { transport.writes },
      calls: { calls(runner) },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
  }

  /// No zmx session exists: `zmx ls` prints "No sessions found in <dir>" and exits 0 (checked against the
  /// bundled zmx 0.8.1 with an empty `ZMX_DIR`). It starts no daemon.
  static func notRunning(abi: ZmxInstallation.ABI) async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let runner = FakeCommandRunner { request in
      if request.executable == zmx, request.arguments.first == "ls" {
        return .ok(abi == .version1 ? "" : "No sessions found in /tmp/zmx-fixture\n")
      }
      if request.executable == "/bin/ps" {
        return .ok("")
      }
      return home.respondCommon(request)
    }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner),
      expected: [],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: ["zmx ls"],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(
    home: AgentHome,
    runner: FakeCommandRunner,
    transport: ZmxFixtureTransport = .init(), codex: CodexEnricher? = nil
  ) -> ZmxSource {
    var config = ZmxSource.Configuration(zmxPath: zmx, enterDelay: .milliseconds(1))
    config.broadcastProcess = AgentHome.broadcastProcess
    config.openTerminal = transport.open
    config.instanceID = ZmxFixtureTransport.instance
    config.controllingTTY = { _ in nil }
    return ZmxSource(
      configuration: config,
      runner: runner, claude: home.claude(runner: runner), codex: codex ?? home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  static func received(_ runner: FakeCommandRunner) -> [PtyWrite] {
    runner.requests(zmx, ["send"]).map { request in
      PtyWrite(target: request.arguments.dropFirst().first ?? "", bytes: lossyUTF8(request.stdin ?? Data()))
    }
  }

  static func calls(_ runner: FakeCommandRunner) -> [String] {
    runner.requests.map { request in
      let tool = (request.executable as NSString).lastPathComponent
      return "\(tool) \(request.arguments.first ?? "")"
    }
  }
}
