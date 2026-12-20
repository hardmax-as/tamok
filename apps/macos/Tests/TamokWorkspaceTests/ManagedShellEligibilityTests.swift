import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct ManagedShellEligibilityTests {
  @Test func onlyPairedHostsAdvertisingASystemShellOfferCreation() async throws {
    let legacy = ShellServer(shell: nil)
    let enabled = ShellServer(shell: "/bin/bash")
    let workspace = try await workspace(legacy, enabled)
    let old = try #require(workspace.host("first"))
    let current = try #require(workspace.host("second"))
    #expect(workspace.managedShellHosts.isEmpty)
    for host in workspace.hosts {
      await host.refreshManagedShell()
    }
    #expect(workspace.managedShellHosts.map(\.id) == [current.id])
    #expect(legacy.reads == [ShellServer.root] && enabled.reads == [ShellServer.root])

    let directory = try #require(current.shellDestination(for: ShellServer.worktree))
    let shell = try #require(try await current.readManagedShell(at: directory))
    let preview = ManagedShellOffer(host: current, destination: directory, shell: shell)
    #expect(preview.matches(current, destination: directory))
    #expect(!preview.matches(old, destination: directory))
    #expect(!preview.matches(current, destination: current.shellProbes.first))
    // Dismissing after preview has no wire action.
    #expect(enabled.reads == [ShellServer.root, ShellServer.worktree])
    #expect(enabled.starts.isEmpty && legacy.starts.isEmpty)
    #expect(enabled.unexpected == 0 && legacy.unexpected == 0)

    enabled.shell = "/usr/local/bin/untrusted"
    await current.refreshManagedShell()
    #expect(workspace.managedShellHosts.isEmpty)
    for host in workspace.hosts {
      await host.setConnected(false)
    }
  }

  @Test func submitReadsExactDirectoryAgainAndSendsOnlyTheConfirmedShell() async throws {
    let server = ShellServer(shell: "/bin/zsh")
    let other = ShellServer(shell: "/bin/bash")
    let workspace = try await workspace(server, other)
    for host in workspace.hosts {
      await host.refreshManagedShell()
    }
    let current = try #require(workspace.host("first"))
    let directory = try #require(current.shellDestination(for: ShellServer.worktree))
    let preview = ManagedShellOffer(host: current, destination: directory, shell: "/bin/zsh")
    server.shell = nil
    await #expect(throws: ConnectionError.self) { try await preview.start(in: workspace) }
    #expect(server.reads.last == ShellServer.worktree)
    #expect(workspace.managedShellHosts.map(\.id) == ["second"])
    #expect(server.starts.isEmpty && other.starts.isEmpty)

    server.shell = "/bin/bash"
    await current.refreshManagedShell()
    await #expect(throws: ConnectionError.self) { try await preview.start(in: workspace) }
    #expect(server.starts.isEmpty)
    let confirmed = ManagedShellOffer(host: current, destination: directory, shell: "/bin/bash")
    let result = try await confirmed.start(in: workspace)
    #expect(result.sessionId == "keeper:confirmed")
    #expect(server.starts == [ShellServer.worktree] && other.starts.isEmpty)
    #expect(server.unexpected == 0 && other.unexpected == 0)
    for host in workspace.hosts {
      await host.setConnected(false)
    }
  }

  @Test func directoryRemovedDuringConfirmationCannotStart() async throws {
    let server = ShellServer(shell: "/bin/bash")
    let workspace = try await workspace(server, ShellServer(shell: nil))
    let host = try #require(workspace.host("first"))
    await host.refreshManagedShell()
    let destination = try #require(host.shellDestination(for: ShellServer.worktree))
    let preview = ManagedShellOffer(host: host, destination: destination, shell: "/bin/bash")
    server.onRead = {
      host.store.apply(.repos(RepoCatalog(repos: [RepoEntry(id: "/repo", name: "repo", kind: .git)], asOf: Date())))
    }
    await #expect(throws: ConnectionError.self) { try await preview.start(in: workspace) }
    #expect(host.canStartManagedShell && server.reads.last == ShellServer.worktree)
    #expect(server.starts.isEmpty && server.unexpected == 0)
    for host in workspace.hosts {
      await host.setConnected(false)
    }
  }

  @Test func reconnectAndReplacementInvalidatePreviewEvenWithTheSamePairingID() async throws {
    let server = ShellServer(shell: "/bin/bash")
    let other = ShellServer(shell: nil)
    let first = try await workspace(server, other)
    let host = try #require(first.host("first"))
    await host.refreshManagedShell()
    let directory = try #require(host.shellProbes.first)
    let preview = ManagedShellOffer(host: host, destination: directory, shell: "/bin/bash")
    let replacement = try await workspace(server, other)
    let newHost = try #require(replacement.host(host.id))
    await newHost.refreshManagedShell()
    await #expect(throws: ConnectionError.self) { try await preview.start(in: replacement) }

    await host.setConnected(false)
    #expect(!host.canStartManagedShell)
    await host.setConnected(true)
    try await waitForCatalog(host)
    #expect(host.shellProbes.first != directory && !host.canStartManagedShell)
    await host.refreshManagedShell()
    #expect(host.canStartManagedShell)
    await #expect(throws: ConnectionError.self) { try await preview.start(in: first) }
    #expect(server.starts.isEmpty && server.unexpected == 0)
    for machine in first.hosts + replacement.hosts {
      await machine.setConnected(false)
    }
  }

  private func workspace(_ first: ShellServer, _ second: ShellServer) async throws -> Workspace {
    let workspace = try Workspace(makeTransport: { record, _ in
      ShellTransport(server: record.id == "first" ? first : second)
    }, records: ShellRecords())
    await workspace.start(restoring: nil)
    for host in workspace.hosts {
      try await waitForCatalog(host)
    }
    return workspace
  }

  private func waitForCatalog(_ host: WorkspaceHost) async throws {
    let deadline = ContinuousClock.now.advanced(by: Readiness.deadline)
    while host.shellProbes.first == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(host.shellProbes.first != nil)
  }
}

private struct ShellRecords: WorkspaceRecordStoring {
  let endpoint: HostEndpoint
  init() throws {
    endpoint = try HostEndpoint(userInput: "http://127.0.0.1")
  }

  func load() -> [SavedWorkspaceHost] {
    ["first", "second"].map { id in
      let record = HostRecord(
        id: id, endpoint: endpoint, deviceId: id, token: "fixture", hostName: id, pairedAt: Date()
      )
      return SavedWorkspaceHost(id: id, endpoint: endpoint, record: record)
    }
  }

  func save(_: HostRecord) {}
  func delete(id _: String) {}
}

private final class ShellServer {
  static let root = StartPlace(repoId: "/repo", path: "/repo")
  static let worktree = StartPlace(repoId: "/repo", path: "/checkout")
  var shell: String?
  var reads: [StartPlace] = []
  var starts: [StartPlace] = []
  var unexpected = 0
  var onRead: (() -> Void)?

  init(shell: String?) {
    self.shell = shell
  }

  func respond(_ frame: ClientFrame, queue: FrameQueue<ServerFrame>) async {
    switch frame {
    case .hello:
      let repo = RepoEntry(id: Self.root.path, name: "repo", kind: .git, worktrees: [
        WorktreeEntry(path: Self.worktree.path, branch: nil, isMain: false),
      ])
      await queue.push(.repos(RepoCatalog(repos: [repo], asOf: Date())))
    case let .ping(nonce):
      await queue.push(.pong(nonce: nonce))
    case let .readStartOptions(id, repo, path):
      onRead?()
      onRead = nil
      reads.append(StartPlace(repoId: repo, path: path))
      var options = StartOptions(requestId: id, repoId: repo, path: path, targets: [], conversations: [])
      options.managedShell = shell
      await queue.push(.startOptions(options))
      await queue.push(.writeResult(requestId: id, error: nil))
    case let .startManagedShell(id, place, selected) where selected == shell:
      starts.append(place)
      await queue.push(.startResult(StartSessionResult(requestId: id, sessionId: "keeper:confirmed", cwd: place.path)))
      await queue.push(.writeResult(requestId: id, error: nil))
    default:
      unexpected += 1
      Issue.record("Unexpected client frame")
    }
  }
}

private nonisolated struct ShellTransport: HostTransport {
  let server: ShellServer
  let queue = FrameQueue<ServerFrame>()

  func connect() async throws(ConnectionError) {}
  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    await server.respond(frame, queue: queue)
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    guard let frame = await queue.next() else { throw .closed }
    return frame
  }

  func close() async {
    await queue.close()
  }
}
