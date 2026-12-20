import Darwin
import Foundation
import Synchronization
@testable import TamokWorkspace
import Testing

/// Sessions the standalone `rosta new` CLI starts live in `<Application Support>/Tamok/rosta`, while the host
/// bundled in Tamok Workspace keeps its own in `<Application Support>/com.hardmax.tamok.workspace/Host/rosta`.
/// Each test builds both under a throwaway home, so no test reads the live user's folders.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct LocalRostaCompanionDiscoveryTests {
  private let root = URL(filePath: "/private/tmp/rc-" + String(UUID().uuidString.prefix(8)))
  private let domain = "local.tamok.rosta-companion." + UUID().uuidString

  private var support: URL {
    root.appending(path: "Library/Application Support", directoryHint: .isDirectory)
  }

  /// Where the standalone CLI keeps its sessions: the companion of a bundled Workspace.
  private var standaloneRosta: URL {
    support.appending(path: "Tamok/rosta", directoryHint: .isDirectory)
  }

  private var repo: URL {
    root.appending(path: "repo", directoryHint: .isDirectory)
  }

  private var attachLog: URL {
    root.appending(path: "attach.log")
  }

  private var bundled: BundledHostInstallation {
    BundledHostInstallation(
      app: root.appending(path: "Tamok Workspace.app"), home: root, identifier: "com.hardmax.tamok.workspace"
    )
  }

  private func cleanUp(_ defaults: UserDefaults?) {
    defaults?.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }

  /// A fake toolchain whose `rosta attach` fallback refuses, like a keeper that does not trust this peer.
  private func prepare(_ defaults: UserDefaults) throws {
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try RostaTestFiles.makeExecutable("#!/bin/sh\nexit 0\n", at: root.appending(path: ".local/bin/tamok-keeper"))
    try RostaTestFiles.makeExecutable(
      "#!/bin/sh\necho \"$*\" >> '\(attachLog.path)'\necho 'Attach refused.' >&2\nexit 1\n",
      at: root.appending(path: ".local/bin/rosta")
    )
    defaults.set([repo.path], forKey: "local.folders")
    defaults.set(repo.path, forKey: "local.selection")
  }

  /// Starts a session folder the way `rosta new` does: folder and metadata first, the keeper's socket after.
  private func startExternalSession(
    _ name: String, in directory: URL, cwd: URL, socketDelay: Duration = .zero
  ) async throws -> Int32 {
    let session = try LocalRosta.reserveSessionDirectory(named: name, in: directory)
    try RostaTestFiles.writePrivate(
      "{\"cwd\":\"\(cwd.path)\",\"command\":\"claude\"}",
      to: session.appending(path: "meta.json")
    )
    try RostaTestFiles.writePrivate("{\"title\":\"External \(name)\"}", to: session.appending(path: "labels.json"))
    if socketDelay > .zero {
      try await Task.sleep(for: socketDelay)
    }
    return try RostaTestFiles.listen(at: session.appending(path: "keeper.v1").path)
  }

  /// Workspace as it opens: started, with one refresh done.
  private func openWorkspace(
    _ defaults: UserDefaults, environment: [String: String] = [:], bundledHost: BundledHostInstallation?
  ) async -> (LocalWorkspace, Workspace) {
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: environment, loginShell: "/bin/zsh", zmxCandidates: [],
      agentDirectories: [], bundledHost: bundledHost
    )
    let workspace = Workspace(local: local)
    await workspace.start(restoring: nil)
    await local.refresh()
    return (local, workspace)
  }

  private func eventually(within limit: Duration = Readiness.deadline, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }

  @Test func companionDirectoriesFollowTheHostRulesAndStayEmptyWhenIsolated() {
    let bundledHost = support.appending(path: "com.hardmax.tamok.workspace/Host", directoryHint: .isDirectory)
    let standaloneHost = support.appending(path: "Tamok", directoryHint: .isDirectory)
    let bundledRosta = bundledHost.appending(path: "rosta", directoryHint: .isDirectory)

    #expect(LocalRosta.companionSessionsDirectories(hostConfigDirectory: bundledHost, environment: [:])
      .map(\.path) == [standaloneRosta.path])
    #expect(LocalRosta.companionSessionsDirectories(hostConfigDirectory: standaloneHost, environment: [:])
      .map(\.path) == [bundledRosta.path])
    // A fixture or contributor bundle with another identifier stays isolated, as in the host.
    let otherBundle = support.appending(path: "local.tamok.fixture-workspace/Host", directoryHint: .isDirectory)
    #expect(LocalRosta.companionSessionsDirectories(hostConfigDirectory: otherBundle, environment: [:]).isEmpty)
    for isolated in [
      ["TAMOK_DATA_DIR": root.appending(path: "data").path],
      ["TAMOK_KEEPER_DIRECTORY": root.appending(path: "keepers").path],
      ["TAMOK_KEEPER_ONLY_DIRECTORY": root.appending(path: "keepers").path],
      ["TAMOK_DISPOSABLE_WORKSPACE": "lane-1"],
    ] {
      #expect(LocalRosta.companionSessionsDirectories(hostConfigDirectory: bundledHost, environment: isolated).isEmpty)
      #expect(LocalRosta.companionSessionsDirectories(hostConfigDirectory: standaloneHost, environment: isolated)
        .isEmpty)
    }
  }

  @Test func companionSessionWithMatchingCwdAppearsAsTabAndAttachesThroughItsOwnSocket() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    try prepare(defaults)
    let keeper = try await startExternalSession("s-ext1", in: standaloneRosta, cwd: repo)
    defer { close(keeper) }

    let (local, workspace) = await openWorkspace(defaults, bundledHost: bundled)
    defer { local.detach() }

    let shell = try #require(local.sessions.first { $0.name == "s-ext1" })
    #expect(shell.isExternalRosta && shell.folder == repo.path && shell.agent == .claude)
    #expect(shell.customTitle == "External s-ext1")
    #expect(workspace.layout.panes.compactMap(\.key).contains(Workspace.key(for: shell.id)))
    #expect(local.attachment(for: shell.id) == nil)

    let fake = FakeKeeper(listenFD: keeper, grants: true)
    defer { fake.stop() }
    local.resume(shell)
    #expect(await eventually { fake.claims.first?.prefix(2) == [1, 0x4E] })
    #expect(local.attachment(for: shell.id) != nil && !local.hasEnded(shell))
    #expect(!(((try? String(contentsOf: attachLog, encoding: .utf8)) ?? "").contains("s-ext1")))

    await local.refresh()
    #expect(local.sessions.filter { $0.name == "s-ext1" }.count == 1)
  }

  /// `Tamok/rosta` is the companion folder of a bundled Workspace and the own folder of a standalone one.
  @Test(arguments: [true, false])
  func newSessionsAppearWithoutManualRefresh(bundledWorkspace: Bool) async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    try prepare(defaults)

    let (local, workspace) = await openWorkspace(defaults, bundledHost: bundledWorkspace ? bundled : nil)
    defer { local.detach() }
    #expect(!FileManager.default.fileExists(atPath: standaloneRosta.path))
    #expect(local.sessions.isEmpty)

    // The first `rosta new` on this Mac creates the standalone folder itself, and binds its socket a moment later.
    let keeper = try await startExternalSession(
      "s-new1", in: standaloneRosta, cwd: repo.appending(path: "sub"), socketDelay: .milliseconds(400)
    )
    defer { close(keeper) }
    #expect(await eventually { local.sessions.contains { $0.name == "s-new1" } })
    let shell = try #require(local.sessions.first { $0.name == "s-new1" })
    #expect(shell.folder == repo.path && shell.rostaDirectory == standaloneRosta.path)
    #expect(workspace.layout.panes.compactMap(\.key).contains(Workspace.key(for: shell.id)))
    #expect(local.attachment(for: shell.id) == nil)

    let second = try await startExternalSession("s-new2", in: standaloneRosta, cwd: repo)
    defer { close(second) }
    #expect(await eventually { local.sessions.contains { $0.name == "s-new2" } })
    #expect(local.sessions.filter { $0.name == "s-new1" }.count == 1)
  }

  /// A refresh can scan a new session folder before its keeper binds `keeper.v1`, and binding the socket inside the
  /// session folder raises no event on the watched folder. The session still appears when the keeper binds it.
  @Test func sessionWhoseKeeperBindsAfterARefreshStillAppears() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    try prepare(defaults)
    let (local, workspace) = await openWorkspace(defaults, bundledHost: bundled)
    defer { local.detach() }

    // Dead sessions that sort first leave stale sockets behind; they must not crowd out the new folder.
    for index in 0 ..< LocalRostaFolderWatch.sessionFolderLimit + 2 {
      let dead = try LocalRosta.reserveSessionDirectory(named: "a-dead\(index)", in: standaloneRosta)
      try close(RostaTestFiles.listen(at: dead.appending(path: "keeper.v1").path))
    }
    let session = try LocalRosta.reserveSessionDirectory(named: "s-slow1", in: standaloneRosta)
    try RostaTestFiles.writePrivate("{\"cwd\":\"\(repo.path)\"}", to: session.appending(path: "meta.json"))
    await local.refresh()
    #expect(!local.sessions.contains { $0.name == "s-slow1" })
    try await Task.sleep(for: .milliseconds(1500))
    let keeper = try RostaTestFiles.listen(at: session.appending(path: "keeper.v1").path)
    defer { close(keeper) }
    #expect(await eventually { local.sessions.contains { $0.name == "s-slow1" } })
  }

  @Test func isolatedDataDirectoryNeverSeesLiveRostaFolders() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    try prepare(defaults)
    // The throwaway home's standalone folder plays the live user's folder here.
    let live = try await startExternalSession("s-live1", in: standaloneRosta, cwd: repo)
    defer { close(live) }
    let livePath = standaloneRosta.appending(path: "s-live1/keeper.v1").path
    var restored = try LocalShell(
      folder: repo.path, socket: #require(SocketIdentity(livePath) as SocketIdentity?),
      externalRostaSession: "s-live1"
    )
    restored.rostaDirectory = standaloneRosta.path
    try defaults.set(JSONEncoder().encode([restored]), forKey: "local.sessions")

    let fake = FakeKeeper(listenFD: live, grants: true)
    defer { fake.stop() }
    let environment = ["TAMOK_DATA_DIR": root.appending(path: "data").path]
    let (local, _) = await openWorkspace(defaults, environment: environment, bundledHost: bundled)
    defer { local.detach() }

    #expect(local.rosta?.companionDirectories.isEmpty == true)
    let later = try await startExternalSession("s-live2", in: standaloneRosta, cwd: repo)
    defer { close(later) }
    try await Task.sleep(for: .seconds(1))
    #expect(local.sessions.map(\.name) == ["s-live1"])

    local.resume(restored)
    try await Task.sleep(for: .milliseconds(300))
    #expect(local.attachment(for: restored.id) == nil)
    #expect(local.message == "This terminal is unavailable. Select its worktree to start a new session.")
    #expect(fake.connections == 0)
  }

  @Test func companionKeeperThatRefusesWorkspaceShowsAClearMessage() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    try prepare(defaults)
    let keeper = try await startExternalSession("s-refuse", in: standaloneRosta, cwd: repo)
    defer { close(keeper) }

    let (local, workspace) = await openWorkspace(defaults, bundledHost: bundled)
    defer { local.detach() }
    let shell = try #require(local.sessions.first { $0.name == "s-refuse" })

    // The keeper closes both the wide and the legacy attach before granting, as when it does not trust the peer.
    let fake = FakeKeeper(listenFD: keeper, grants: false)
    defer { fake.stop() }
    local.resume(shell)
    #expect(await eventually { fake.claims.map { $0[1] } == [0x4E, 0x4C] })
    #expect(await eventually { local.attachment(for: shell.id) == nil })
    #expect(((try? String(contentsOf: attachLog, encoding: .utf8)) ?? "").contains("attach s-refuse"))
    #expect(local.message?.contains("refused") == true)
    #expect(local.message?.contains("rosta attach s-refuse") == true)
    #expect(!local.hasEnded(shell))
  }
}

/// A keeper socket's other end. It answers every connection in the background, so liveness probes never fill the
/// listen backlog, records each attach claim, and grants or refuses it.
private final nonisolated class FakeKeeper: Sendable {
  private struct State {
    var connections = 0
    var claims: [[UInt8]] = []
    var stopped = false
  }

  private let listenFD: Int32
  private let grants: Bool
  private let state = Mutex(State())
  private let finished = DispatchSemaphore(value: 0)

  init(listenFD: Int32, grants: Bool) {
    self.listenFD = listenFD
    self.grants = grants
    DispatchQueue.global().async { [self] in serve() }
  }

  var connections: Int {
    state.withLock { $0.connections }
  }

  var claims: [[UInt8]] {
    state.withLock { $0.claims }
  }

  func stop() {
    state.withLock { $0.stopped = true }
    finished.wait()
  }

  private func serve() {
    var granted: [Int32] = []
    defer {
      granted.forEach { close($0) }
      finished.signal()
    }
    while !state.withLock({ $0.stopped }) {
      var poller = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
      guard poll(&poller, 1, 50) == 1 else { continue }
      let client = accept(listenFD, nil, nil)
      guard client >= 0 else { continue }
      state.withLock { $0.connections += 1 }
      guard let claim = Self.readClaim(client) else {
        close(client)
        continue
      }
      state.withLock { $0.claims.append(claim) }
      if grants {
        var grant: [UInt8] = [1, 0x47, 0, 0] + Array("COMPANION".utf8)
        _ = write(client, &grant, grant.count)
        granted.append(client)
      } else {
        close(client)
      }
    }
  }

  /// The wide `N` claim is 8 bytes, the legacy `L` claim 4. A liveness probe closes without sending one.
  private static func readClaim(_ client: Int32) -> [UInt8]? {
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    guard let head = readExact(client, count: 2), head[0] == 1, head[1] == 0x4E || head[1] == 0x4C,
          let tail = readExact(client, count: head[1] == 0x4E ? 6 : 2)
    else { return nil }
    return head + tail
  }

  private static func readExact(_ fd: Int32, count: Int) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: count)
    var offset = 0
    while offset < count {
      let read = Darwin.read(fd, &bytes[offset], count - offset)
      if read > 0 {
        offset += read
      } else if read < 0, errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    return bytes
  }
}
