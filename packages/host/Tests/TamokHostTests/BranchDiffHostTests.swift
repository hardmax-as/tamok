import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The "Whole PR" view over a real server (TAM-54): `readBranchDiff` answers with one `branchDiff` frame and one
/// `writeResult`, is never audited, and the fixture world's "Refactor auth middleware" compares its two commits
/// with the recorded pull request's base.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct BranchDiffHostTests {
  @Test func fixtureWorktreesWholePrIsItsTwoCommitsAgainstTheRecordedBase() async throws {
    let worktrees = ChangesHostTests.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    let session = FixtureDemo.auth(source: "fixture", now: Date()).session.copy(id: "fixture:auth")
    let diff = try await worktrees.service().branchDiff(for: session)
    #expect(diff.branch == "feat/auth")
    #expect(diff.baseRef == "origin/main", "the recorded pull request's base")
    #expect(diff.commits == 2)
    #expect(diff.files.map(\.file.path) == ["README.md", "docs/auth.md"])
    #expect(diff.files.map(\.file.status) == [.modified, .added])
    let readme = diff.files[0].lines.filter { $0.kind == .added }.map(\.text)
    #expect(readme.contains("Sessions use cookies."))
    #expect(!diff.files.contains { $0.file.path.hasPrefix("src/") }, "uncommitted work is not in the PR")
  }

  @Test func readBranchDiffAnswersWithAFrameThenOneResultAndIsNotAudited() async throws {
    let worktrees = ChangesHostTests.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    let host = try await TestHost.start(changes: worktrees.service())
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    try await client.send(.readBranchDiff(requestId: "b1", sessionId: "fixture:auth"))
    let frames = try await client.receive { $0.contains { $0.writeResult("b1") != nil } }
    let diffs = frames.compactMap(\.branchDiff)
    #expect(diffs.count == 1)
    #expect(diffs.first?.files.count == 2)
    #expect(frames.last?.writeResult("b1") == .some(nil), "the diff arrives before the result")

    try await client.send(.readBranchDiff(requestId: "b2", sessionId: "fixture:docs"))
    #expect(try await client.receive { $0.writeResult("b2") }?.code == .notSupported)
    try await client.send(.readBranchDiff(requestId: "b3", sessionId: "fixture:nope"))
    #expect(try await client.receive { $0.writeResult("b3") }?.code == .unknownSession)
    #expect(await host.runtime.audit.entries().isEmpty, "reads are not audited")
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  @Test func anOversizedWholePrIsCutToOneFrame() {
    let text = String(repeating: "z", count: WireLimits.maxDiffLineCharacters)
    let files = (0 ..< 4).map { index in
      BranchDiffFile(
        file: ChangedFile(path: "f\(index).txt", status: .added),
        lines: (0 ..< WireLimits.maxDiffLines / 4).map { DiffLine(kind: .added, text: text, newLine: $0) }
      )
    }
    let diff = BranchDiff(
      sessionId: "s", branch: "b", baseRef: "origin/main", mergeBase: "abc", commits: 1, files: files,
      capturedAt: Date()
    )
    let frame = ClientConnection.branchDiffFrame(diff)
    guard case let .branchDiff(cut) = frame else {
      Issue.record("expected a branchDiff frame")
      return
    }
    #expect(cut.truncated)
    #expect(cut.lineCount < diff.lineCount)
    #expect(cut.files.count == 4, "every file stays listed")
    #expect((ClientConnection.encode(frame)?.utf8.count ?? .max) <= WireLimits.maxFrameBytes)
  }
}

extension ServerFrame {
  var branchDiff: BranchDiff? {
    guard case let .branchDiff(value) = self else { return nil }
    return value
  }
}
