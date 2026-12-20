import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorktreeCleanupHostTests {
  private struct TempRepo {
    let root: URL
    let main: URL
    let clean: URL
    let dirty: URL
  }

  private static func runGit(_ args: [String], in directory: URL) async throws -> String {
    let runner = ProcessCommandRunner()
    let env = GitEnvironment.make(GitCommand.controls.merging([
      "GIT_AUTHOR_NAME": "Test",
      "GIT_AUTHOR_EMAIL": "test@example.com",
      "GIT_COMMITTER_NAME": "Test",
      "GIT_COMMITTER_EMAIL": "test@example.com",
    ]) { _, new in new })
    let result = try await runner.run(CommandRequest(
      "/usr/bin/git",
      ["-C", directory.path] + args,
      timeout: .seconds(10),
      maxOutputBytes: 64 * 1024,
      environment: env,
      inheritsEnvironment: false
    ))
    guard result.status == 0 else {
      let err = String(bytes: result.stderr, encoding: .utf8) ?? ""
      throw WireError(code: .adapterFailed, message: "git \(args.joined(separator: " ")) failed: \(err)")
    }
    return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func realURL(_ url: URL) -> URL {
    guard let resolved = realpath(url.path, nil) else { return url }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }

  private static func makeTempRepoWithWorktrees() async throws -> TempRepo {
    let root = try realURL(makeTempDirectory())
    let main = root.appending(path: "demo-repo")
    let clean = root.appending(path: "wt-clean")
    let dirty = root.appending(path: "wt-dirty")
    try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)

    _ = try await runGit(["init", "-b", "main"], in: main)
    try Data(repeating: 0x41, count: 8192).write(to: main.appending(path: "README.md"))
    _ = try await runGit(["add", "README.md"], in: main)
    _ = try await runGit(["commit", "-m", "initial"], in: main)
    _ = try await runGit(["worktree", "add", "-b", "feat/clean", clean.path], in: main)
    _ = try await runGit(["worktree", "add", "-b", "feat/dirty", dirty.path], in: main)
    try Data("uncommitted change\n".utf8).write(to: dirty.appending(path: "scratch.txt"))
    return TempRepo(root: root, main: realURL(main), clean: realURL(clean), dirty: realURL(dirty))
  }

  private static func makeActiveSession(cwd: String) -> SessionSummary {
    var session = SessionSummary(
      id: "active-1",
      title: "Working in clean",
      agent: "claude",
      source: "fixture",
      cwd: cwd,
      state: .idle,
      statusSource: .heuristic,
      updatedAt: Date(),
      capabilities: [.readScreen, .sendText, .closeSession]
    )
    session.inboxRow = InboxRow(
      lastActivityAt: Date(),
      pullRequest: PullRequestBadge(number: 12, state: .merged, title: "Merged feature")
    )
    return session
  }

  @Test func scansDiskUsageDirtyFilesAndLiveSessionsOverWebSocket() async throws {
    let repo = try await Self.makeTempRepoWithWorktrees()
    let repos = RepoCatalogSource.keeperRepository(repo.main.path)
    await repos.poll()

    let host = try await TestHost.start(repos: repos)
    defer { Task { await host.stop() } }
    await host.fixture.add(Self.makeActiveSession(cwd: repo.clean.path))
    await host.runtime.registry.refresh(sourceID: "fixture")

    let phone = try await host.pairDevice(name: "Phone")
    let client = host.connect(token: phone.token)
    defer { client.close() }
    try await client.hello(deviceId: phone.deviceId)
    _ = try await client.receive()

    try await client.send(.readWorktreeCleanup(requestId: "scan-1"))
    let report = try await client.receive { frame -> WorktreeCleanupReport? in
      guard case let .worktreeCleanup(id, report) = frame, id == "scan-1" else { return nil }
      return report
    }
    #expect(try await client.receive { $0.writeResult("scan-1") } == nil)
    #expect(report.items.count == 3)

    let mainItem = try #require(report.items.first { $0.path == repo.main.path })
    #expect(mainItem.isMainCheckout && !mainItem.canDelete && mainItem.diskBytes > 0)

    let cleanItem = try #require(report.items.first { $0.path == repo.clean.path })
    #expect(!cleanItem.isMainCheckout && cleanItem.dirtyFileCount == 0)
    #expect(cleanItem.hasLiveTerminal && cleanItem.activeAgentNames == ["claude"])
    #expect(cleanItem.pullRequest?.state == .merged && !cleanItem.canDelete)

    let dirtyItem = try #require(report.items.first { $0.path == repo.dirty.path })
    #expect(dirtyItem.dirtyFileCount == 1 && dirtyItem.isDirty && dirtyItem.canDelete && !dirtyItem.isSafeToClean)
  }

  @Test func enforcesSafetyGuardsAndAuditsRemovalsOverWebSocket() async throws {
    let repo = try await Self.makeTempRepoWithWorktrees()
    let repos = RepoCatalogSource.keeperRepository(repo.main.path)
    await repos.poll()

    let host = try await TestHost.start(repos: repos)
    defer { Task { await host.stop() } }
    await host.fixture.add(Self.makeActiveSession(cwd: repo.clean.path))
    await host.runtime.registry.refresh(sourceID: "fixture")

    let phone = try await host.pairDevice(name: "Phone")
    let client = host.connect(token: phone.token)
    defer { client.close() }
    try await client.hello(deviceId: phone.deviceId)
    _ = try await client.receive()

    try await client.send(.removeWorktree(
      requestId: "rm-unknown", repositoryRoot: repo.main.path, path: repo.root.appending(path: "elsewhere").path,
      confirmDirty: true
    ))
    #expect(try await client.receive { $0.writeResult("rm-unknown") }?.code == .notSupported)

    try await client.send(.removeWorktree(
      requestId: "rm-main", repositoryRoot: repo.main.path, path: repo.main.path, confirmDirty: true
    ))
    #expect(try await client.receive { $0.writeResult("rm-main") }?.code == .refused)

    try await client.send(.removeWorktree(
      requestId: "rm-busy", repositoryRoot: repo.main.path, path: repo.clean.path, confirmDirty: true
    ))
    #expect(try await client.receive { $0.writeResult("rm-busy") }?.code == .refused)

    try await client.send(.removeWorktree(
      requestId: "rm-dirty-soft", repositoryRoot: repo.main.path, path: repo.dirty.path, confirmDirty: false
    ))
    #expect(try await client.receive { $0.writeResult("rm-dirty-soft") }?.code == .refused)

    try await host.fixture.closeSession(sessionID: "active-1", force: true)
    await host.runtime.registry.refresh(sourceID: "fixture")

    try await client.send(.removeWorktree(
      requestId: "rm-clean", repositoryRoot: repo.main.path, path: repo.clean.path, confirmDirty: false
    ))
    #expect(try await client.receive { $0.writeResult("rm-clean") } == nil)
    #expect(!FileManager.default.fileExists(atPath: repo.clean.path))

    try await client.send(.removeWorktree(
      requestId: "rm-dirty-force", repositoryRoot: repo.main.path, path: repo.dirty.path, confirmDirty: true
    ))
    #expect(try await client.receive { $0.writeResult("rm-dirty-force") } == nil)
    #expect(!FileManager.default.fileExists(atPath: repo.dirty.path))

    let outcomes = await host.runtime.audit.outcomes().filter { $0.kind == .removeWorktree }
    #expect(outcomes.map(\.result) == ["notSupported", "refused", "refused", "refused", "ok", "ok"])
    #expect(outcomes.map(\.detail) == ["force-dirty", "force-dirty", "force-dirty", "clean", "clean", "force-dirty"])
  }
}
