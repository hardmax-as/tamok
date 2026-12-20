import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ScrollbackAndFolderOrderTests {
  @Test func loadingOlderTerminalHistoryPrependsInsteadOfReplacing() throws {
    let snapshot = ScreenSnapshot(sessionId: "s1", columns: 80, rows: 24, vt: "live", capturedAt: .now)
    let cursor1 = TerminalHistoryCursor(instance: String(repeating: "a", count: 64), offset: 200)
    let cursor2 = TerminalHistoryCursor(instance: String(repeating: "a", count: 64), offset: 100)

    var reading = TerminalHistoryReading.live
    reading.begin(at: snapshot)
    let req1 = try #require(reading.request)
    reading.receive(TerminalHistory(text: "line 3\nline 4", columns: 80, older: cursor1), for: req1)
    #expect(reading.page?.text == "line 3\nline 4")
    #expect(reading.page?.older == cursor1)

    reading.loadOlder()
    let req2 = try #require(reading.request)
    reading.receive(TerminalHistory(text: "line 1\nline 2", columns: 80, older: cursor2), for: req2)
    #expect(reading.page?.text == "line 1\nline 2\nline 3\nline 4")
    #expect(reading.page?.older == cursor2)

    // Reaching the beginning of scrollback keeps accumulated history and clears cursor.
    reading.loadOlder()
    let req3 = try #require(reading.request)
    reading.receive(nil, for: req3)
    #expect(reading.page?.text == "line 1\nline 2\nline 3\nline 4")
    #expect(reading.page?.older == nil)
  }

  @Test func workingWorktreeRanksAboveMainWithOldIdleShells() throws {
    let now = Date(timeIntervalSince1970: 10000)
    let repo = "/dev/tamok"
    let worktree = "/dev/tamok-wt"
    let shell1 = SessionSummary(
      id: "shell1", title: "tamok", agent: "shell", source: "keeper", cwd: repo,
      state: .idle, statusSource: .programStatus, updatedAt: now.addingTimeInterval(-3600), repoRoot: repo
    )
    let working = SessionSummary(
      id: "gem1", title: "Lead Takeover", agent: "gemini", source: "keeper", cwd: worktree,
      state: .working, statusSource: .hook, updatedAt: now, repoRoot: repo
    )
    let catalog = RepoCatalog(repos: [
      RepoEntry(id: repo, name: "tamok", kind: .git, worktrees: [
        WorktreeEntry(path: repo, branch: "main", isMain: true),
        WorktreeEntry(path: worktree, branch: "feat/live", isMain: false),
      ]),
    ], asOf: now)
    let groups = InboxLayout.make(
      sessions: [shell1, working], catalog: catalog,
      preferences: InboxPreferences(mode: .folder), now: now
    )
    let group = try #require(groups.first)
    #expect(group.sections.map(\.title) == ["feat/live", "main"])
    #expect(group.sections[0].sessions.map(\.id) == ["gem1"])
    #expect(group.sections[1].sessions.map(\.id) == ["shell1"])
  }

  @Test func fileReferencesPreserveBacktickedPathsWithSpacesAndUnicode() {
    let cloudPDF = "/Users/demo/Library/Mobile Documents/CloudDocs/Documents/Travel Notes/sample_receipt.pdf"
    let sample = """
    Found `\(cloudPDF)`
    and Søknad/årsoppgjør.csv plus /Users/demo/Mobile\\ Documents/notes.md.
    """
    let refs = FileReferences.scan(sample)
    #expect(refs.map(\.path) == [
      cloudPDF,
      "Søknad/årsoppgjør.csv",
      "/Users/demo/Mobile Documents/notes.md",
    ])
  }
}
