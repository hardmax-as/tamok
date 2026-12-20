import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// `tamok` arguments, parsed by hand.
@Suite(.timeLimit(.minutes(5)))
struct TamokCLIParseTests {
  private func parse(_ arguments: [String], brief: String = "from a file") throws -> TamokCLI.Command {
    try TamokCLI.parse(arguments) { _ in brief }
  }

  @Test func listTargetsAndAttach() throws {
    #expect(try parse(["ls"]) == .list(json: false))
    #expect(try parse(["ls", "--json"]) == .list(json: true))
    #expect(try parse(["targets", "/repo/app"]) == .targets("/repo/app"))
    #expect(try parse(["attach", "tmux:default:%3"]) == .attach("tmux:default:%3"))
    let relative = try parse(["targets", "app/../app"])
    let here = FileManager.default.currentDirectoryPath
    #expect(relative == .targets(URL(fileURLWithPath: here).appending(path: "app").standardizedFileURL.path))
  }

  @Test func startTakesTheFolderAgentBranchBriefParentAndTarget() throws {
    guard case let .start(request) = try parse([
      "start", "/repo/app", "--agent", "codex", "--branch", "feat/x", "--parent", "zmx:lead-1",
      "--brief-file", "-", "--target", "t1",
    ]) else {
      Issue.record("not a start")
      return
    }
    #expect(request.path == "/repo/app" && request.agent == .codex && request.newBranch == "feat/x")
    #expect(request.brief == "from a file" && request.target == "t1" && request.parentSessionId == "zmx:lead-1")
    #expect(request.requestId.hasPrefix("cli-"))
    guard case let .start(plain) = try parse(["start", "/repo/app", "--agent", "claude"]) else { return }
    #expect(plain.brief.isEmpty && plain.newBranch == nil && plain.target == nil && plain.parentSessionId == nil)
  }

  @Test func eventsAndSSHTunnelParseCleanly() throws {
    #expect(try parse(["events", "--json"]) == .events(json: true, limit: nil))
    #expect(try parse(["events", "--json", "--once"]) == .events(json: true, limit: 1))
    #expect(try parse(["events", "--json", "--limit", "3"]) == .events(json: true, limit: 3))
    #expect(try parse(["events", "--once"]) == .events(json: false, limit: 1))
    guard case let .sshTunnel(tunnel) = try parse([
      "ssh-tunnel", "alice@box", "--local-port", "47801", "--remote-port", "47800", "--print",
    ]) else {
      Issue.record("expected ssh-tunnel")
      return
    }
    #expect(tunnel.printOnly && tunnel.spec.destination == "alice@box" && tunnel.spec.localPort == 47801)
  }

  @Test func mistakesAreUsageErrors() {
    let mistakes: [[String]] = [
      ["start", "/repo"], ["start", "/repo", "--agent", "gpt"], ["start", "--agent", "codex"],
      ["start", "/repo", "--agent", "codex", "--brief", "a", "--brief-file", "b"], ["start", "/repo", "--agent"],
      ["start", "/repo", "--agent", "codex", "--parent", "bad id"],
      ["start", "/repo", "--agent", "codex", "--parent", "a", "--parent", "b"],
      ["start", "/repo", "--agent", "codex", "--force", "yes"], ["ls", "-l"], ["targets"], ["attach"], ["send", "x"],
      ["events", "--once", "--limit", "2"], ["events", "--limit", "0"], ["events", "--limit", "abc"],
      ["ssh-tunnel", "alice@box", "--bind", "0.0.0.0"], ["ssh-tunnel", "alice@box;id"],
    ]
    for arguments in mistakes {
      #expect(throws: TamokCLI.ParseError.self, "\(arguments)") { try parse(arguments) }
    }
  }

  @Test func terminalTextLosesEverySequenceAndControlCharacter() {
    #expect(LocalCommand.plain("a\u{1B}[1;31mb\u{1B}[0m") == "ab")
    #expect(LocalCommand.plain("x\u{1B}]0;evil title\u{07}y") == "xy")
    #expect(LocalCommand.plain("x\u{1B}]8;;https://e.invalid\u{1B}\\y") == "xy")
    #expect(LocalCommand.plain("bell\u{07} back\u{08} c1\u{9B}2J ok") == "bell back c12J ok")
    #expect(LocalCommand.plain("two\nlines") == "two\nlines")
  }

  @Test func theTableShowsPlainOneLineTitles() {
    let row = LocalCommand.Row(
      id: "zmx:a", title: "Fix \u{1B}[31mlogin\u{1B}[0m\nnow", agent: "claude", state: "idle", source: "zmx",
      cwd: nil, branch: nil, attach: nil
    )
    #expect(TamokCLI.table([row]) == "SESSION\tSTATE\tAGENT\tTITLE\tFOLDER\nzmx:a\tidle\tclaude\tFix login now\t-")
  }
}

/// `tamok` against a running host over its local socket: the sessions, the targets of a catalog folder, and an
/// audited start that needs no paired phone and that no phone can impersonate.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct TamokCLIHostTests {
  private func fixtureHost(_ directory: URL) async throws -> TestHost {
    let repos = RepoCatalogSource { date in RepoCatalogReading(catalog: RepoCatalog(
      repos: [RepoEntry(id: directory.path, name: "CLI test", kind: .folder)], asOf: date
    )) }
    let host = try await TestHost.start(fixtureCode: "CLITEST1", repos: repos)
    await repos.poll()
    return host
  }

  private func client(_ host: TestHost) -> TamokCLI.Client {
    TamokCLI.Client(directory: host.runtime.config.dataDirectory)
  }

  @Test func listsSessionsAndTheTargetsOfACatalogFolderOnly() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }
    let rows = try await client(host).post("/cli/sessions", [String: String](), as: [LocalCommand.Row].self)
    #expect(rows.contains { $0.id == "fixture:docs" })
    #expect(rows.allSatisfy { $0.attach == nil }, "fixture sessions have no attach client")
    let targets = try await client(host).post(
      "/cli/targets", LocalCommand.TargetsRequest(path: directory.path), as: LocalCommand.Targets.self
    )
    #expect(targets.repoId == directory.path && !targets.targets.isEmpty)
    await #expect(throws: LocalCommand.Failure.self) {
      try await client(host).post(
        "/cli/targets", LocalCommand.TargetsRequest(path: "/not/in/the/catalog"), as: LocalCommand.Targets.self
      )
    }
  }

  @Test func aStartIsAuditedAsTheLocalCommandAndRepeatsIdempotently() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }
    let request = LocalCommand.StartRequest(
      requestId: "cli-1", path: directory.path, newBranch: nil, agent: .codex, brief: "from the command", target: nil
    )
    let result = try await client(host).post("/cli/start", request, as: StartSessionResult.self)
    #expect(result.error == nil)
    let session = try #require(result.sessionId)
    #expect(await host.runtime.registry.session(session) != nil)
    let again = try await client(host).post("/cli/start", request, as: StartSessionResult.self)
    #expect(again == result, "the same request id starts nothing new")
    let starts = await host.runtime.audit.entries().filter { $0.kind == .startSession }
    #expect(starts.allSatisfy { $0.deviceId == LocalCommand.deviceId })
    #expect(starts.contains { $0.result == "ok" })

    // A phone cannot claim the local command's device id.
    let phone = StartSessionRequest(
      sourceId: "fixture", targetId: "fixture", place: StartPlace(repoId: directory.path, path: directory.path),
      agent: .codex, brief: ""
    )
    let refused = await host.runtime.server.starts.start(phone, requestId: "phone-1", deviceId: LocalCommand.deviceId)
    #expect(refused.error?.code == .unauthorized)
  }

  @Test func attachRefusesASessionWithoutAnAttachClient() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }
    await #expect(throws: LocalCommand.Failure.self) {
      _ = try await TamokCLI.execute(.attach("fixture:docs"), client: client(host))
    }
    await #expect(throws: LocalCommand.Failure.self) {
      _ = try await TamokCLI.execute(.attach("fixture:none"), client: client(host))
    }
  }

  @Test func aTmuxSessionAttachesThroughItsOwnSocketAndPane() async throws {
    let (world, _) = try await TmuxConformance.runningWithRunner(screen: "")
    defer { world.cleanup() }
    let source = try #require(world.source as? TmuxSource)
    _ = try await source.discover()
    #expect(await source.attachCommand(sessionID: "tmux:default:%2") == [
      TmuxConformance.tmux, "-S", TmuxConformance.socket, "select-window", "-t", "%2", ";", "select-pane", "-t", "%2",
      ";", "attach-session", "-t", "%2",
    ])
    #expect(await source.attachCommand(sessionID: "tmux:default:%9") == nil)
  }
}
