import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// A Workspace with an isolated local terminal store and one live fixture loopback host, plus two folders: `worktree`
/// for the tab under test and `elsewhere` for a session `cwd` or a second checkout. Call `cleanUp()` when done.
@MainActor
struct LoopbackHostFixture {
  let workspace: Workspace
  let host: WorkspaceHost
  let local: LocalWorkspace
  let worktree: URL
  let elsewhere: URL
  private let root: URL
  private let defaults: UserDefaults
  private let domain: String

  init(prefix: String) async throws {
    domain = "tamok.test.\(prefix)." + UUID().uuidString
    defaults = try #require(UserDefaults(suiteName: domain))
    root = URL(filePath: "/private/tmp/tamok-\(prefix)-" + String(UUID().uuidString.prefix(8)))
    worktree = root.appending(path: "worktree")
    elsewhere = root.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    local = LocalWorkspace(
      defaults: defaults, home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      zmxCandidates: [], agentDirectories: []
    )
    let machine = FixtureMachine(id: "local-mac", name: "Local Mac")
    let endpoint = try HostEndpoint(userInput: "http://127.0.0.1:7680")
    workspace = Workspace(
      makeTransport: { _, _ in machine.makeTransport() },
      records: LoopbackHostRecordStore(endpoint: endpoint), defaults: defaults, local: local
    )
    await workspace.start(restoring: nil)
    host = try #require(workspace.hosts.first)
    for _ in 0 ..< 50 where !host.store.connection.isLive {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(host.store.connection.isLive)
  }

  func cleanUp() async {
    await host.setConnected(false)
    defaults.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }
}

/// One saved loopback host record.
struct LoopbackHostRecordStore: WorkspaceRecordStoring {
  let endpoint: HostEndpoint

  func load() throws -> [SavedWorkspaceHost] {
    let record = HostRecord(
      id: "local-mac", endpoint: endpoint, deviceId: "dev-local",
      token: "token", hostName: "Local Mac", pairedAt: Date()
    )
    return [SavedWorkspaceHost(id: "local-mac", endpoint: endpoint, record: record)]
  }

  func save(_: HostRecord) throws {}
  func delete(id _: String) throws {}
}
