import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// The "Whole PR" view on the app side (TAM-54): the store keeps the latest branch diff per session, caps it
/// again and forgets it with the session; the demo host answers like the real one.
@Suite(.timeLimit(.minutes(5)))
struct BranchDiffClientTests {
  static func diff(_ session: String, files: Int = 1, lines: Int = 1, text: String = "x") -> BranchDiff {
    BranchDiff(
      sessionId: session, branch: "feat/x", baseRef: "origin/main", mergeBase: "abc123", commits: 2,
      files: (0 ..< files).map { index in
        BranchDiffFile(
          file: ChangedFile(path: "f\(index).swift", status: .modified),
          lines: (0 ..< lines).map { DiffLine(kind: .added, text: text, newLine: $0) }
        )
      },
      capturedAt: Date()
    )
  }

  @Test func storeKeepsTheLatestBranchDiffAndForgetsItWithTheSession() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]))
    #expect(store.branchDiff(for: "a") == nil, "nil until the host answered")
    store.apply(.branchDiff(Self.diff("a")))
    #expect(store.branchDiff(for: "a")?.commits == 2)
    store.apply(.branchDiff(Self.diff("a", files: 3)))
    #expect(store.branchDiff(for: "a")?.files.count == 3, "a new answer replaces the old one")
    store.apply(.sessionRemoved(seq: 2, id: "a"))
    #expect(store.branchDiff(for: "a") == nil)
  }

  @Test func storeCapsFilesLinesAndText() {
    let store = HostStore()
    let long = String(repeating: "l", count: WireLimits.maxDiffLineCharacters + 50)
    store.apply(.branchDiff(Self.diff("a", files: 2, lines: WireLimits.maxDiffLines, text: long)))
    let diff = try? #require(store.branchDiff(for: "a"))
    #expect(diff?.lineCount == WireLimits.maxDiffLines, "the lines of all files together are capped")
    #expect(diff?.files.last?.lines.isEmpty == true)
    #expect(diff?.truncated == true)
    #expect(diff?.files.first?.lines.first?.text.count == WireLimits.maxDiffLineCharacters)

    store.apply(.branchDiff(Self.diff("b", files: WireLimits.maxChangedFiles + 20, lines: 0)))
    #expect(store.branchDiff(for: "b")?.files.count == WireLimits.maxChangedFiles)
    #expect(store.branchDiff(for: "b")?.truncated == true)
  }

  @Test func demoHostAnswersTheWholePrAndRefusesSessionsWithoutOne() async throws {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.connection == .live && !store.sessions.isEmpty })

    try await connection.readBranchDiff(sessionId: "demo-auth")
    let diff = try #require(store.branchDiff(for: "demo-auth"))
    #expect(diff.baseRef == "origin/main")
    #expect(diff.commits == 3)
    #expect(diff.files.map(\.file.path).contains("src/auth/session.ts"))
    #expect(diff.files.allSatisfy { !$0.lines.isEmpty || $0.binary })

    do {
      try await connection.readBranchDiff(sessionId: "demo-notes")
      Issue.record("main has no pull request to compare")
    } catch {
      guard case let .server(wire) = error else {
        Issue.record("expected a server error, got \(error)")
        return
      }
      #expect(wire.code == .refused)
    }
    await connection.stop()
  }
}
