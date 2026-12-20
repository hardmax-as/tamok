import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ZmxCoexistenceTests {
  private static func version(_ modern: Bool) -> String {
    modern ? "zmx\t\t1.0.2\nsocket_dir\t/modern" : "zmx\t\t0.8.1\nsocket_dir\t/legacy"
  }

  @Test func sameNameInTwoDirectoriesReadsAndWritesThroughItsOwnAdapter() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let legacy = try #require(ZmxInstallation(executable: "/legacy/zmx", versionOutput: Self.version(false)))
    let modern = try #require(ZmxInstallation(executable: "/modern/zmx", versionOutput: Self.version(true)))
    let runner = FakeCommandRunner { request in
      if [legacy.executable, modern.executable].contains(request.executable) {
        let newer = request.executable == modern.executable
        if request.arguments.first != "version" {
          #expect(request.environment["ZMX_DIR"] == (newer ? "/modern" : "/legacy"))
        }
        switch request.arguments.first {
        case "version": return .ok(Self.version(newer))
        case "ls": return .ok("name=shared\tpid=\(newer ? 102 : 101)\tclients=0\tcreated=123")
        case "history": return .ok(newer ? "modern screen" : "legacy screen")
        default: return nil
        }
      }
      if request.executable == "/bin/ps" {
        return .ok("101 1 /bin/sh\n102 1 /bin/sh")
      }
      return home.respondCommon(request)
    }
    let oldPeer = ZmxFixtureTransport()
    let newPeer = ZmxFixtureTransport(abi: .version1)
    var config = ZmxSource.Configuration(zmxPath: legacy.executable)
    config.installations = [legacy, modern]
    config.instanceID = ZmxFixtureTransport.instance
    config.controllingTTY = { _ in nil }
    config.openTerminal = { path, pid, created, shell, abi in
      let peer = pid == 101 ? oldPeer : newPeer
      try #require(path == (pid == 101 ? "/legacy/shared" : "/modern/shared"))
      return try peer.open(path: path, pid: pid, created: created, shell: shell, abi: abi)
    }
    let source = ZmxSource(
      configuration: config,
      runner: runner,
      claude: home.claude(runner: runner),
      codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let rows = try await source.discover()
    try #require(rows.count == 2 && rows[0].id != rows[1].id)
    #expect(try await source.screen(sessionID: rows[0].id)?.vt == "legacy screen")
    #expect(try await source.screen(sessionID: rows[1].id)?.vt == "modern screen")
    try await source.send(key: .enter, sessionID: rows[1].id)
    #expect(oldPeer.writes.isEmpty)
    #expect(newPeer.writes == [PtyWrite(target: "shared", bytes: "\r")])
    try await source.send(key: .enter, sessionID: rows[0].id)
    #expect(oldPeer.writes == newPeer.writes)
  }

  /// How one installation's `zmx ls` can fail: an error such as a timeout, a failed exit, or more than 1 MiB.
  enum ListFailure: CaseIterable, Sendable {
    case error, status, overflow

    var result: CommandResult? {
      switch self {
      case .error: nil
      case .status: CommandResult(status: 1, stdout: Data())
      case .overflow: .ok(String(repeating: "x", count: 1024 * 1024 + 1))
      }
    }
  }

  /// The CLIs whose `zmx ls` fails, and how.
  final class FailingLists: Sendable {
    let failure: ListFailure
    let executables = Mutex<Set<String>>([])

    init(_ failure: ListFailure) {
      self.failure = failure
    }
  }

  /// Claude in 0.8.1's namespace and Codex in 1.x's, each behind its own peer.
  private static func splitSource(
    home: AgentHome, lists: FailingLists, old: ZmxFixtureTransport, new: ZmxFixtureTransport
  ) throws -> ZmxSource {
    let legacy = try #require(ZmxInstallation(executable: "/legacy/zmx", versionOutput: version(false)))
    let modern = try #require(ZmxInstallation(executable: "/modern/zmx", versionOutput: version(true)))
    let rows = ZmxConformance.list.split(separator: "\n").map(String.init)
    let runner = FakeCommandRunner { request in
      if [legacy.executable, modern.executable].contains(request.executable) {
        let newer = request.executable == modern.executable
        let failing = lists.executables.withLock { $0.contains(request.executable) }
        switch request.arguments.first {
        case "version": return .ok(version(newer))
        case "ls" where failing: return lists.failure.result
        case "ls": return .ok(rows[newer ? 1 : 0])
        case "history": return .ok("")
        default: return nil
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(ZmxConformance.processes)
      }
      return home.respondCommon(request)
    }
    var config = ZmxSource.Configuration(zmxPath: legacy.executable, enterDelay: .milliseconds(1))
    config.installations = [legacy, modern]
    config.instanceID = ZmxFixtureTransport.instance
    config.controllingTTY = { _ in nil }
    config.openTerminal = { path, pid, created, shell, abi in
      try (pid == 10001 ? old : new).open(path: path, pid: pid, created: created, shell: shell, abi: abi)
    }
    return ZmxSource(
      configuration: config, runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  /// Claude runs under 0.8.1 and Codex under 1.x. When 0.8.1's list fails, Codex stays live and still passes its
  /// re-validation. Claude stays listed, without input, until 0.8.1 lists again. Only both failing fails discovery.
  @Test(arguments: ListFailure.allCases)
  func oneFailedListLeavesTheOtherInstallationLive(_ failure: ListFailure) async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let lists = FailingLists(failure)
    let oldPeer = ZmxFixtureTransport()
    let newPeer = ZmxFixtureTransport(abi: .version1)
    let source = try Self.splitSource(home: home, lists: lists, old: oldPeer, new: newPeer)
    let before = try await source.discover()
    try #require(before.map(\.agent) == ["claude", "codex"])
    try #require(before.allSatisfy { $0.capabilities.isSuperset(of: [.sendText, .liveDraft]) })

    lists.executables.withLock { $0 = ["/legacy/zmx"] }
    let during = try await source.discover()
    #expect(Set(during.map(\.id)) == Set(before.map(\.id)), "both rows keep their identity")
    let claude = try #require(during.first { $0.agent == "claude" })
    let codex = try #require(during.first { $0.agent == "codex" })
    #expect(claude.capabilities.isDisjoint(with: [.sendText, .sendKeys, .liveDraft, .answerPermission]))
    #expect(codex.capabilities.isSuperset(of: [.sendText, .sendKeys, .liveDraft]))
    await #expect(throws: SourceError.self) { try await source.send(key: .enter, sessionID: claude.id) }
    try await source.send(text: "go", sessionID: codex.id)
    #expect(oldPeer.writes.isEmpty)
    #expect(newPeer.writes.map(\.target) == ["supa-codex", "supa-codex"])

    lists.executables.withLock { $0 = ["/legacy/zmx", "/modern/zmx"] }
    await #expect(throws: SourceError.self) { try await source.discover() }

    lists.executables.withLock { $0 = [] }
    #expect(try await Set(source.discover().map(\.id)) == Set(before.map(\.id)))
    try await source.send(key: .enter, sessionID: claude.id)
    #expect(oldPeer.writes == [PtyWrite(target: "supa-claude", bytes: "\r")])
  }

  /// The same failure seen by the periodic probe, through the detector and the registry. The registered source
  /// stays, so Codex keeps its row and its input while 0.8.1's list fails. Claude's last session ending in 0.8.1
  /// leaves the source registered too.
  @Test(arguments: ListFailure.allCases, [false, true])
  func aFailedProbeListKeepsTheRegisteredSource(_ failure: ListFailure, executableRemoved: Bool) async throws {
    let home = try AgentHome.make()
    let temp = try TempDirectory()
    defer { home.cleanup() }
    defer { temp.cleanup() }
    let legacy = try temp.write("legacy/zmx", "").path
    let modern = try temp.write("modern/zmx", "").path
    for path in [legacy, modern] {
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }
    let lists = FailingLists(failure)
    let ended = SharedValue(false)
    let runner = Self.probedCLIs(home: home, legacy: legacy, modern: modern, lists: lists, ended: ended)
    let context = TerminalProbeContext(
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner), claimed: SharedValue([])
    )
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    let probe = SourceRegistration.zmxProbe(context, candidates: [legacy, modern])
    let detector = SourceDetector(registry: registry, probes: [probe], log: { _ in })
    try #require(await detector.check() == ["zmx"])
    await registry.start()
    defer { Task { await registry.stop() } }
    let before = await registry.sessions
    try #require(before.map(\.agent).sorted() == ["claude", "codex"])
    let codex = try #require(before.first { $0.agent == "codex" })
    let claude = try #require(before.first { $0.agent == "claude" })

    lists.executables.withLock { $0 = [legacy] }
    if executableRemoved {
      try FileManager.default.removeItem(atPath: legacy)
    }
    #expect(await detector.check() == ["zmx"], "one failed list must not unregister zmx")
    await registry.refresh(sourceID: "zmx")
    #expect(await registry.inventories["zmx"]?.complete == false)
    #expect(await Set(registry.sessions.map(\.id)) == Set(before.map(\.id)))
    #expect(await registry.session(codex.id)?.capabilities == codex.capabilities)
    #expect(await registry.session(claude.id)?.capabilities.contains(.sendText) == false)

    if executableRemoved {
      try Data().write(to: URL(fileURLWithPath: legacy))
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: legacy)
    }
    lists.executables.withLock { $0 = [] }
    #expect(await detector.check() == ["zmx"])
    await registry.refresh(sourceID: "zmx")
    #expect(await registry.session(claude.id)?.capabilities == claude.capabilities)

    ended.set(true)
    #expect(await detector.check() == ["zmx"], "0.8.1 with no sessions leaves the set unchanged")
    await registry.refresh(sourceID: "zmx")
    #expect(await registry.sessions.map(\.id) == [codex.id])
    #expect(await registry.session(codex.id)?.capabilities == codex.capabilities)
  }

  /// Claude under the 0.8.1 CLI at `legacy` and Codex under 1.x at `modern`. 0.8.1 lists nothing once `ended`.
  private static func probedCLIs(
    home: AgentHome, legacy: String, modern: String, lists: FailingLists, ended: SharedValue<Bool>
  ) -> FakeCommandRunner {
    let rows = ZmxConformance.list.split(separator: "\n").map(String.init)
    return FakeCommandRunner { request in
      if [legacy, modern].contains(request.executable) {
        let newer = request.executable == modern
        switch request.arguments.first {
        case "version": return .ok(version(newer))
        case "ls" where lists.executables.withLock { $0.contains(request.executable) }: return lists.failure.result
        case "ls": return .ok(!newer && ended.value ? "" : rows[newer ? 1 : 0])
        case "history": return .ok("")
        default: return nil
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(ZmxConformance.processes)
      }
      return home.respondCommon(request)
    }
  }
}
