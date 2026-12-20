import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// A source with one fixed session and nothing else.
private struct OneSessionSource: SessionSource {
  let id: String

  func discover() async throws -> [SessionSummary] {
    [SessionSummary(
      id: "\(id):one", title: "one", agent: "shell", source: id, cwd: nil, state: .idle, statusSource: .heuristic,
      updatedAt: Date(timeIntervalSince1970: 1_800_000_000), capabilities: [.readScreen]
    )]
  }

  func changes() -> AsyncStream<Void> {
    AsyncStream { _ in }
  }

  func transcript(sessionID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    []
  }

  func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    nil
  }

  func send(text _: String, sessionID _: String) async throws {}
  func send(key _: TerminalKey, sessionID _: String) async throws {}
  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {}
}

private final class Switch: Sendable {
  private let value: Mutex<Bool>
  init(_ on: Bool) {
    value = Mutex(on)
  }

  var isOn: Bool {
    value.withLock { $0 }
  }

  func set(_ on: Bool) {
    value.withLock { $0 = on }
  }
}

private final class LogLines: Sendable {
  private let lines = Mutex<[String]>([])
  func append(_ line: String) {
    lines.withLock { $0.append(line) }
  }

  var all: [String] {
    lines.withLock { $0 }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct SourceDetectionTests {
  private static func probe(_ id: String, _ running: Switch) -> SourceProbe {
    SourceProbe(id: id, isActive: { running.isOn }, make: { OneSessionSource(id: id) })
  }

  @Test func registersOnlyRunningToolsAndLogsTheirNames() async {
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    let log = LogLines()
    let detector = SourceDetector(
      registry: registry,
      probes: [Self.probe("zmx", Switch(false)), Self.probe("herdr", Switch(true)), Self.probe("tmux", Switch(true))],
      log: { log.append($0) }
    )
    #expect(await detector.check() == ["herdr", "tmux"])
    #expect(await registry.sourceIDs == ["herdr", "tmux"])
    #expect(log.all == ["sources: active herdr, tmux"])
    // Nothing changed: no new log line, no re-registration.
    _ = await detector.check()
    #expect(log.all.count == 1)
  }

  @Test func aToolStartedLaterIsPickedUpAndAStoppedOneDisappears() async {
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    let tmux = Switch(false)
    let log = LogLines()
    let detector = SourceDetector(registry: registry, probes: [Self.probe("tmux", tmux)], log: { log.append($0) })
    _ = await detector.check()
    await registry.start()
    defer { Task { await registry.stop() } }
    #expect(await registry.sessions.isEmpty)
    #expect(log.all == ["sources: none active"])

    tmux.set(true)
    _ = await detector.check()
    #expect(await registry.session("tmux:one") != nil)

    tmux.set(false)
    _ = await detector.check()
    #expect(await registry.session("tmux:one") == nil)
    #expect(await registry.sourceIDs.isEmpty)
    #expect(log.all == ["sources: none active", "sources: active tmux", "sources: none active"])
  }

  @Test func rechecksPeriodically() async throws {
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    let herdr = Switch(false)
    let detector = SourceDetector(
      registry: registry, probes: [Self.probe("herdr", herdr)], interval: .milliseconds(20), log: { _ in }
    )
    await detector.start()
    herdr.set(true)
    try await eventually { await registry.sourceIDs == ["herdr"] }
    await detector.stop()
  }

  @Test func realProbesCoverEveryAdapterInOrder() {
    let ids = SourceRegistration.probes().map(\.id)
    #expect(ids == [
      "zmx",
      "herdr",
      "tmux",
      "zellij",
      "wezterm",
      "kitty",
      "cmux",
      "rex",
      "paradev",
      "t3code",
      "orca",
      "terminal",
      "pi",
      "opencode",
    ])
  }

  /// A tool that runs but refuses Tamok until the user changes a setting is not registered, and its reason is
  /// logged once (kitty without remote control, cmux in its default access mode; TAM-51).
  @Test func aToolThatNeedsASettingIsLoggedOnceAndNotRegistered() async {
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    let log = LogLines()
    let allowed = Switch(false)
    let cmux = SourceProbe(
      id: "cmux",
      check: { allowed.isOn ? .active : .needsSetup("needs Settings > Automation > Socket control mode") },
      make: { OneSessionSource(id: "cmux") }
    )
    let detector = SourceDetector(registry: registry, probes: [cmux], log: { log.append($0) })
    #expect(await detector.check().isEmpty)
    #expect(await registry.sourceIDs.isEmpty)
    _ = await detector.check()
    #expect(log.all == [
      "sources: none active", "sources: cmux found, needs Settings > Automation > Socket control mode",
    ])
    #expect(await detector.needingSetup() == ["cmux": "needs Settings > Automation > Socket control mode"])
    allowed.set(true)
    #expect(await detector.check() == ["cmux"])
    #expect(await registry.sourceIDs == ["cmux"])
    #expect(await detector.needingSetup().isEmpty)
    #expect(log.all.last == "sources: active cmux")
  }

  @Test(arguments: ["0.8.1", "1.0.0", "1.0.1", "1.0.2"])
  func discoveryAndInteractiveUseTheSameCompatibleStandaloneZmx(version: String) async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let newer = try temp.write("new/zmx", "")
    let compatible = try temp.write("standalone/zmx", "")
    for file in [newer, compatible] {
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
    let runner = FakeCommandRunner { request in
      switch request.arguments {
      case ["version"]:
        let found = request.executable == compatible.path ? version : "2.0.0"
        return .ok("zmx\t\t\(found)\nsocket_dir\t/private/tmp/zmx-test")
      case ["ls"]: return .ok("name=test\tpid=42\tclients=0\tcreated=1795800001")
      default: return nil
      }
    }
    let context = TerminalProbeContext(
      runner: runner, claude: ClaudeCodeEnricher(runner: runner), codex: CodexEnricher(),
      worktrees: WorktreeResolver(runner: runner), claimed: SharedValue([])
    )
    let probe = SourceRegistration.zmxProbe(context, candidates: [newer.path, compatible.path])
    try #require(await probe.isActive())
    let source = try #require(probe.make() as? ZmxSource)
    let installation = try await source.interactiveInstallation(source.configuration.installations.first)
    #expect(installation.directory.path == "/private/tmp/zmx-test")
    #expect(installation.abi == (version == "0.8.1" ? .packed081 : .version1))
    #expect(runner.requests(newer.path, []).map(\.arguments) == [["version"]])
    #expect(runner.requests(compatible.path, []).map(\.arguments) == [["version"], ["ls"], ["version"]])
  }

  @Test func refusesUnknownReleaseAndSkipsAnEmptyCompatibleInstallation() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let unknown = try temp.write("unknown/zmx", "")
    let empty = try temp.write("empty/zmx", "")
    let active = try temp.write("active/zmx", "")
    let legacy = try temp.write("legacy/zmx", "")
    for file in [unknown, empty, active, legacy] {
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
    let runner = FakeCommandRunner { request in
      switch request.arguments {
      case ["version"]:
        let version = switch request.executable {
        case unknown.path: "1.1.0"
        case legacy.path: "0.8.1"
        default: "1.0.2"
        }
        return .ok("zmx\t\t\(version)\nsocket_dir\t/tmp/fixture")
      case ["ls"]: return .ok(request.executable == empty.path ? "" : "name=fixture\tpid=24")
      default: return nil
      }
    }
    let context = TerminalProbeContext(
      runner: runner, claude: ClaudeCodeEnricher(runner: runner), codex: CodexEnricher(),
      worktrees: WorktreeResolver(runner: runner), claimed: SharedValue([])
    )
    let unsupported = SourceRegistration.zmxProbe(context, candidates: [unknown.path])
    guard case let .needsSetup(hint) = await unsupported.check() else {
      Issue.record("An unknown release must explain which versions are supported")
      return
    }
    #expect(hint.contains(ZmxInstallation.supportedVersions))
    #expect(runner.requests(unknown.path, []).map(\.arguments) == [["version"]])
    let probe = SourceRegistration.zmxProbe(context, candidates: [empty.path, active.path, legacy.path, active.path])
    try #require(await probe.isActive())
    let source = try #require(probe.make() as? ZmxSource)
    #expect(try await source.interactiveInstallation(source.configuration.installations.first).executable == active
      .path)
  }

  @Test func findsExecutablesOnlyInTheGivenDirectories() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let tool = try temp.write("bin/faketool", "#!/bin/sh\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    _ = try temp.write("bin/notexec", "x")
    let dirs = ["/nonexistent", temp.url.appending(path: "bin").path]
    #expect(ExecutableLocator.find("faketool", in: dirs) == tool.path)
    #expect(ExecutableLocator.find("notexec", in: dirs) == nil)
    #expect(ExecutableLocator.find("../bin/faketool", in: dirs) == nil)
  }

  @Test func socketProbeTellsAListeningServerFromAStaleFile() throws {
    let dir = "/tmp/tamok-sock-\(getpid())-\(UInt32.random(in: 0 ... 99999))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let path = dir + "/s"
    #expect(!UnixSocket.isListening(path))
    let fd = socket(AF_UNIX, PlatformSocket.stream, 0)
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      let bytes = Array(path.utf8)
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    #expect(bound == 0)
    #expect(UnixSocket.isSocketFile(path))
    #expect(!UnixSocket.isListening(path), "bound but not listening is a stale socket")
    #expect(listen(fd, 8) == 0) // never accepted: each probe takes a backlog slot
    #expect(UnixSocket.isListening(path))
    #expect(UnixSocket.listening(in: dir) == [path])
  }
}
