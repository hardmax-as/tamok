#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

enum KeeperConformance {
  /// Both fake keepers are this test process, so the process scan (TAM-144) finds the same Claude session, the shared
  /// `AgentHome` one, under each: the scan's agent replaces the keeper's app label and adds the transcript.
  static func running(screen: String) async throws -> ConformanceWorld {
    let root = try keeperScratch()
    let home = try AgentHome.make()
    do {
      let legacy = try Endpoint(root: root, name: "legacy")
      let current = try Endpoint(root: root, name: "current")
      let source = KeeperSource(path: root.path, identity: identity(home))
      _ = try await source.discover()
      let olderWatch = try legacy.watch("blocked\tquestion\t\talpha\tReview\tWaiting\n")
      let newerWatch = try current.watch("screen-v1\nworking\t\t\tbeta\tBuild\tCompiling\n")
      let follower = Task { for await _ in source.changes() {} }
      do {
        // Under a full parallel run the keeper's watch queue and the identity scan can take a while.
        try await eventually(timeout: .seconds(30)) { try await source.discover().count == 2 }
      } catch {
        follower.cancel()
        throw error
      }
      return ConformanceWorld(
        source: source, expected: [
          ExpectedSession(
            id: legacy.name, agent: "claude", state: .needsYou(reason: .question), statusSource: .programStatus,
            target: legacy.name, capabilities: [.readTranscript]
          ),
          ExpectedSession(
            id: current.name, agent: "claude", state: .working, statusSource: .programStatus,
            target: current.name, capabilities: [.readScreen, .readTranscript]
          ),
        ],
        received: { legacy.unexpectedInput(olderWatch) + current.unexpectedInput(newerWatch) },
        calls: { [] }, probesWhenNotRunning: [],
        cleanup: {
          follower.cancel()
          for handle in [olderWatch, newerWatch, legacy.listener, current.listener] {
            try? handle.close()
          }
          try? FileManager.default.removeItem(at: root)
          home.cleanup()
        },
        replyToScreen: { try current.reply(toScreenWith: screen) }
      )
    } catch {
      try? FileManager.default.removeItem(at: root)
      home.cleanup()
      throw error
    }
  }

  /// A shell under this process, the keeper, running the `AgentHome` Claude session.
  static func identity(_ home: AgentHome) -> KeeperIdentity {
    let keeper = getpid()
    let runner = FakeCommandRunner { request in
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok("\(keeper) 1 tamok-keeper\n20001 \(keeper) -zsh\n\(AgentHome.claudePid) 20001 claude\n")
      }
      return home.respondCommon(request)
    }
    return KeeperIdentity(
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  static func notRunning() async throws -> ConformanceWorld {
    let root = try keeperScratch()
    do {
      return try await ConformanceWorld(
        source: registeredSource(root), expected: [], received: { [] }, calls: { [] },
        probesWhenNotRunning: [], cleanup: { try? FileManager.default.removeItem(at: root) }
      )
    } catch {
      try? FileManager.default.removeItem(at: root)
      throw error
    }
  }

  private static func registeredSource(_ root: URL) async throws -> any SessionSource {
    let config = try HostConfig.load(environment: [
      "TAMOK_DATA_DIR": root.path, "TAMOK_KEEPER_ONLY_DIRECTORY": root.path,
    ])
    let probes = SourceRegistration.probes(for: config)
    try #require(probes.map(\.id) == ["keeper"])
    let probe = try #require(probes.first)
    try #require(await probe.isActive())
    return probe.make()
  }

  private struct Endpoint {
    let name: String
    let listener: FileHandle

    init(root: URL, name: String) throws {
      self.name = name
      let dir = root.appending(path: name)
      try SecureFile.ensureDirectory(dir)
      listener = try keeperListener(dir.appending(path: "keeper.v1"))
    }

    func watch(_ rows: String) throws -> FileHandle {
      let peer = try acceptKeeperTestPeer(listener)
      try #require(try peer.read(upToCount: 4) == Data([1, 0x57, 1, 0]))
      try peer.write(contentsOf: Data(rows.utf8))
      return peer
    }

    func reply(toScreenWith vt: String) throws {
      let peer = try acceptKeeperTestPeer(listener)
      defer { try? peer.close() }
      try #require(try peer.read(upToCount: 4) == Data([1, 0x53, 0, 0]))
      var length = UInt32(vt.utf8.count).bigEndian
      var packet = Data([1, 0x53, 91, 27])
      withUnsafeBytes(of: &length) { packet.append(contentsOf: $0) }
      packet.append(contentsOf: vt.utf8)
      try peer.write(contentsOf: packet)
      try #require(shutdown(peer.fileDescriptor, Int32(SHUT_WR)) == 0)
      // After reading EOF the adapter closes its end. Reject trailing host commands on this connection.
      #expect(try peer.read(upToCount: 1) == nil)
    }

    /// The watch handshake and each expected screen request have already been consumed. Any remaining
    /// watch input or queued connection is unexpected, including an unrecognized command.
    func unexpectedInput(_ watch: FileHandle) -> [PtyWrite] {
      [watch, listener].compactMap { handle in
        var ready = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&ready, 1, 0) != 0 else { return nil }
        return PtyWrite(
          target: name,
          bytes: handle === watch ? "<unexpected watch traffic>" : "<unexpected connection>"
        )
      }
    }
  }
}
