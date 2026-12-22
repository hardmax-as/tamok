import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// The Changes tab on the app side (TAM-23): the store keeps the latest changes and diffs per session, caps
/// them again, drops stale diffs and forgets both with the session; the demo host's dirty worktree reads,
/// commits and pushes with the real host's rules.
@Suite(.timeLimit(.minutes(5)))
struct ChangesClientTests {
  static func changes(_ session: String, files: [String]) -> ServerFrame {
    .changes(WorktreeChanges(
      sessionId: session, branch: "feat/x", files: files.map { ChangedFile(path: $0, status: .modified) },
      capturedAt: Date()
    ))
  }

  @Test func storeKeepsChangesAndDiffsAndDropsStaleOnes() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]))
    #expect(store.changes(for: "a") == nil, "nil until the host answered")
    store.apply(Self.changes("a", files: ["x.swift", "y.swift"]))
    let long = String(repeating: "l", count: WireLimits.maxDiffLineCharacters + 50)
    store.apply(.fileDiff(FileDiff(sessionId: "a", path: "x.swift", lines: [DiffLine(kind: .added, text: long)])))
    store.apply(.fileDiff(FileDiff(sessionId: "a", path: "y.swift", lines: [])))
    #expect(store.changes(for: "a")?.files.count == 2)
    #expect(store.diff(sessionId: "a", path: "x.swift")?.lines.first?.text.count == WireLimits.maxDiffLineCharacters)

    // x.swift was committed: its diff is stale and goes.
    store.apply(Self.changes("a", files: ["y.swift"]))
    #expect(store.diff(sessionId: "a", path: "x.swift") == nil)
    #expect(store.diff(sessionId: "a", path: "y.swift") != nil)

    store.apply(.sessionRemoved(seq: 2, id: "a"))
    #expect(store.changes(for: "a") == nil, "gone with its session")
    #expect(store.diff(sessionId: "a", path: "y.swift") == nil)
  }

  @Test func storeCapsWhatTheWireSends() {
    let store = HostStore()
    let files = (0 ..< 400).map { ChangedFile(path: String(repeating: "p", count: 2000) + "\($0)", status: .added) }
    let checks = (0 ..< 90).map { PullRequestCheck(name: "c\($0)", state: .passing) }
    store.apply(.changes(WorktreeChanges(
      sessionId: "a", branch: "b", files: files,
      pullRequest: PullRequestDetail(
        number: 1,
        title: String(repeating: "t", count: 900),
        state: .open,
        checkRuns: checks
      ),
      capturedAt: Date()
    )))
    let changes = store.changes(for: "a")
    #expect(changes?.files.count == WireLimits.maxChangedFiles)
    #expect(changes?.files.allSatisfy { $0.path.count <= WireLimits.maxPathCharacters } == true)
    #expect(changes?.pullRequest?.checkRuns.count == WireLimits.maxPullRequestChecks)
    #expect((changes?.pullRequest?.title.count ?? 0) <= WireLimits.maxPreviewCharacters)
  }

  /// A host that needs longer than `requestTimeout` for git is still waited for: each read gets the time the host's own
  /// git limits allow.
  @Test(arguments: ["changes", "diff", "branchDiff"])
  func gitReadsWaitLongerThanAnOrdinaryRequest(_ read: String) async throws {
    let store = HostStore()
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let connection = HostConnection(store: store, deviceId: "phone", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    try #require(await eventually { store.connection == .live })
    let wire = try #require(factory.all.first)
    let request = Task {
      switch read {
      case "changes": try await connection.readChanges(sessionId: "a")
      case "diff": try await connection.readDiff(sessionId: "a", path: "x.swift")
      default: try await connection.readBranchDiff(sessionId: "a")
      }
    }
    try #require(await eventually { await Self.readId(in: wire.sent) != nil })
    let id = try #require(await Self.readId(in: wire.sent))
    // Three times the ordinary limit (`Fixtures.fast`: 300 ms) before the host answers.
    try await Task.sleep(for: .milliseconds(900))
    await wire.deliver(.writeResult(requestId: id, error: nil))
    try await request.value
    await connection.stop()
  }

  private static func readId(in frames: [ClientFrame]) -> String? {
    frames.lazy.compactMap { frame -> String? in
      switch frame {
      case let .readChanges(id, _), let .readDiff(id, _, _), let .readBranchDiff(id, _): id
      default: nil
      }
    }.first
  }

  func demo() async -> (HostStore, HostConnection) {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.connection == .live && !store.sessions.isEmpty })
    return (store, connection)
  }

  @Test func demoWorktreeReadsCommitsAndPushes() async throws {
    let (store, connection) = await demo()

    try await connection.readChanges(sessionId: "demo-auth")
    let changes = try #require(store.changes(for: "demo-auth"))
    #expect(changes.files.count == 3)
    #expect(changes.pullRequest?.number == 128)
    #expect(changes.upstream?.ahead == 1)
    try await connection.readDiff(sessionId: "demo-auth", path: "src/auth/redirect.ts")
    #expect(store.diff(sessionId: "demo-auth", path: "src/auth/redirect.ts")?.lines
      .contains { $0.kind == .added } == true)

    await #expect(throws: ConnectionError.self) { try await connection.readChanges(sessionId: "demo-cache") }
    await #expect(throws: ConnectionError.self) {
      try await connection.commit(
        sessionId: "demo-auth",
        message: " ",
        paths: ["src/auth/redirect.ts"],
        confirmDefaultBranch: false
      )
    }
    try await connection.commit(
      sessionId: "demo-auth", message: "fix: redirect", paths: ["src/auth/redirect.ts"], confirmDefaultBranch: false
    )
    #expect(store.changes(for: "demo-auth")?.files.count == 2)
    #expect(store.changes(for: "demo-auth")?.upstream?.ahead == 2)
    try await connection.push(sessionId: "demo-auth", confirmDefaultBranch: false)
    #expect(store.changes(for: "demo-auth")?.upstream?.ahead == 0)
    await connection.stop()
  }

  @Test func demoCommitWithVersionsNamesTheCommitAndRefusesAnotherVersion() async throws {
    let (store, connection) = await demo()
    try await connection.readChanges(sessionId: "demo-auth")
    let listed = try #require(store.changes(for: "demo-auth"))
    let file = try #require(listed.files.first { $0.path == "src/auth/redirect.ts" })
    let version = try #require(file.version, "the demo sends versions like a current host")
    #expect(listed.head != nil)

    do {
      try await connection.commit(
        sessionId: "demo-auth", message: "fix: redirect", files: [CommitFile(path: file.path, version: "older")],
        confirmDefaultBranch: false
      )
      Issue.record("a version the host does not have must be refused")
    } catch let .server(error) {
      #expect(error.code == .refused)
    }
    #expect(store.changes(for: "demo-auth")?.files.count == 3)

    try await connection.commit(
      sessionId: "demo-auth", message: "fix: redirect\n\nOne return path.",
      files: [CommitFile(path: file.path, version: version)], confirmDefaultBranch: false
    )
    #expect(store.changes(for: "demo-auth")?.files.count == 2)
    #expect(store.changes(for: "demo-auth")?.head?.subject == "fix: redirect")
    #expect(store.changes(for: "demo-auth")?.head != listed.head)
    await connection.stop()
  }

  @Test func demoMainNeedsTheSecondConfirmation() async throws {
    let (store, connection) = await demo()
    do {
      try await connection.commit(
        sessionId: "demo-notes",
        message: "m",
        paths: ["CHANGELOG.md"],
        confirmDefaultBranch: false
      )
      Issue.record("a commit to main without confirmation must fail")
    } catch {
      #expect(error == .server(WireError(
        code: .needsConfirmation,
        message: "You are about to commit to main. Confirm to go ahead."
      )))
    }
    try await connection.commit(
      sessionId: "demo-notes",
      message: "m",
      paths: ["CHANGELOG.md"],
      confirmDefaultBranch: true
    )
    #expect(store.changes(for: "demo-notes")?.files.isEmpty == true)
    await connection.stop()
  }
}
