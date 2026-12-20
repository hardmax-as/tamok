import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The Changes tab over a real server (TAM-23): reads answer with a frame and one `writeResult` and are never
/// audited; commit and push are audited writes that send fresh changes first. The fixture world's
/// "Refactor auth middleware" gets a throwaway repository under /tmp with three changed files and the recorded
/// pull request.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct ChangesHostTests {
  /// Commit and push run real git against a temporary bare remote and then refresh the Changes view
  /// before the host answers. On a fully loaded machine that has taken more than the client's 5-second
  /// default, so the receives that wait for those results get a longer deadline.
  static let gitWriteTimeout: Duration = .seconds(30)

  static func worktrees() -> FixtureWorktrees {
    FixtureWorktrees(directory: URL(fileURLWithPath: "/tmp/tamok-changes-tests-\(UUID().uuidString)"))
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func fixtureWorktreeHasThreeChangesAndTheRecordedPullRequest() async throws {
    let worktrees = Self.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    let session = FixtureDemo.auth(source: "fixture", now: Date()).session.copy(id: "fixture:auth")
    let changes = try await worktrees.service().changes(for: session)
    #expect(changes.branch == "feat/auth")
    #expect(changes.upstream == BranchComparison(ref: "origin/feat/auth", ahead: 1, behind: 0))
    #expect(changes.defaultBranch == BranchComparison(ref: "origin/main", ahead: 2, behind: 0))
    #expect(changes.files.map(\.path) == ["src/legacy/check.ts", "src/middleware/auth.ts", "src/middleware/session.ts"])
    #expect(changes.files.map(\.status) == [.deleted, .modified, .untracked])
    #expect(changes.pullRequest?.number == 30)
    #expect(changes.pullRequest?.checkRuns.map(\.name) == ["swift", "Proof"])

    // Other fixture sessions point at folders that do not exist.
    let docs = FixtureDemo.docs(source: "fixture", now: Date()).session.copy(id: "fixture:docs")
    await #expect(throws: ChangesService.notAWorktree) { try await worktrees.service().changes(for: docs) }

    // Seeding again restores the three changes after a commit.
    try await worktrees.service().commit(
      for: session, message: "wip", paths: ["src/middleware/auth.ts"], confirmDefaultBranch: false
    )
    #expect(try await worktrees.service().changes(for: session).files.count == 2)
    try await worktrees.seed()
    #expect(try await worktrees.service().changes(for: session).files.count == 3)
  }

  @Test func readsAnswerWithAFrameThenOneResultAndAreNotAudited() async throws {
    let worktrees = Self.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    let host = try await TestHost.start(changes: worktrees.service())
    defer { Task { await host.stop() } }
    let client = try await connected(host)
    defer { client.close() }

    try await client.send(.readChanges(requestId: "c1", sessionId: "fixture:auth"))
    let frames = try await client.receive { $0.contains { $0.writeResult("c1") != nil } }
    let changes = frames.compactMap(\.worktreeChanges)
    #expect(changes.count == 1)
    #expect(changes.first?.files.count == 3)
    #expect(frames.last?.writeResult("c1") == .some(nil), "the changes arrive before the result")

    try await client.send(.readDiff(requestId: "c2", sessionId: "fixture:auth", path: "src/middleware/auth.ts"))
    let diffFrames = try await client.receive { $0.contains { $0.writeResult("c2") != nil } }
    let diff = try #require(diffFrames.compactMap(\.fileDiff).first)
    #expect(diff.lines.contains { $0.kind == .added && $0.text.contains("clearCookie") })

    try await client.send(.readDiff(requestId: "c3", sessionId: "fixture:auth", path: "../../etc/passwd"))
    #expect(try await client.receive { $0.writeResult("c3") }?.code == .refused)
    try await client.send(.readChanges(requestId: "c4", sessionId: "fixture:docs"))
    #expect(try await client.receive { $0.writeResult("c4") }?.code == .notSupported)
    try await client.send(.readChanges(requestId: "c5", sessionId: "fixture:nope"))
    #expect(try await client.receive { $0.writeResult("c5") }?.code == .unknownSession)
    #expect(await host.runtime.audit.entries().isEmpty, "reads are not audited")
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func commitAndPushAreAuditedWritesThatSendFreshChanges() async throws {
    let worktrees = Self.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    let host = try await TestHost.start(changes: worktrees.service())
    defer { Task { await host.stop() } }
    let client = try await connected(host)
    defer { client.close() }

    let message = "feat(auth): one middleware"
    try await client.send(.commit(
      requestId: "w1", sessionId: "fixture:auth", message: message,
      paths: ["src/middleware/auth.ts", "src/middleware/session.ts"], confirmDefaultBranch: false
    ))
    let frames = try await client.receive(timeout: Self.gitWriteTimeout) { $0.contains { $0.writeResult("w1") != nil } }
    #expect(frames.last?.writeResult("w1") == .some(nil))
    let fresh = try #require(frames.compactMap(\.worktreeChanges).last)
    #expect(fresh.files.map(\.path) == ["src/legacy/check.ts"])
    #expect(fresh.upstream?.ahead == 2)

    try await client.send(.push(requestId: "w2", sessionId: "fixture:auth", confirmDefaultBranch: false))
    let pushed = try await client.receive(timeout: Self.gitWriteTimeout) { $0.contains { $0.writeResult("w2") != nil } }
    #expect(pushed.last?.writeResult("w2") == .some(nil))
    #expect(pushed.compactMap(\.worktreeChanges).last?.upstream?.ahead == 0)

    let audit = await host.runtime.audit.outcomes()
    #expect(audit.map(\.kind) == [.commit, .push])
    #expect(audit.map(\.result) == ["ok", "ok"])
    #expect(audit.first?.byteCount == message.utf8.count)
    #expect(audit.allSatisfy { $0.sessionId == "fixture:auth" })
    #expect(await host.fixture.recordedWrites.isEmpty, "nothing is typed into the agent's terminal")
  }

  @Test func aRefusedCommitIsAuditedWithItsReason() async throws {
    let worktrees = Self.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    let host = try await TestHost.start(changes: worktrees.service())
    defer { Task { await host.stop() } }
    let client = try await connected(host)
    defer { client.close() }

    try await client.send(.commit(
      requestId: "w3", sessionId: "fixture:auth", message: "x", paths: ["README.md"], confirmDefaultBranch: false
    ))
    #expect(try await client.receive(timeout: Self.gitWriteTimeout) { $0.writeResult("w3") }?.code == .refused)
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["refused"])
  }

  @Test func oversizedDiffsAreCutToOneFrame() {
    let lines = (0 ..< WireLimits.maxDiffLines).map { index in
      DiffLine(kind: .added, text: String(repeating: "z", count: WireLimits.maxDiffLineCharacters), newLine: index)
    }
    let frame = ClientConnection.diffFrame(FileDiff(sessionId: "s", path: "p", lines: lines))
    guard case let .fileDiff(diff) = frame else {
      Issue.record("expected a fileDiff frame")
      return
    }
    #expect(diff.truncated)
    #expect(diff.lines.count < lines.count)
    #expect((ClientConnection.encode(frame)?.utf8.count ?? .max) <= WireLimits.maxFrameBytes)
  }

  private func connected(_ host: TestHost) async throws -> WSClient {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return client
  }
}

extension ServerFrame {
  var worktreeChanges: WorktreeChanges? {
    guard case let .changes(value) = self else { return nil }
    return value
  }

  var fileDiff: FileDiff? {
    guard case let .fileDiff(value) = self else { return nil }
    return value
  }
}

extension SessionSummary {
  func copy(id: String) -> SessionSummary {
    var copy = self
    copy.id = id
    return copy
  }
}
