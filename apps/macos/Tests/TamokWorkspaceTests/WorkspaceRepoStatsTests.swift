import AppKit
import Foundation
import SwiftUI
import Synchronization
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceRepoStatsTests {
  @Test func compactCountFormattingCoversSmallThousandsAndMillions() {
    #expect(RepoStatsFormatter.compactCount(-5) == "0")
    #expect(RepoStatsFormatter.compactCount(0) == "0")
    #expect(RepoStatsFormatter.compactCount(12) == "12")
    #expect(RepoStatsFormatter.compactCount(842) == "842")
    #expect(RepoStatsFormatter.compactCount(999) == "999")
    #expect(RepoStatsFormatter.compactCount(1000) == "1k")
    #expect(RepoStatsFormatter.compactCount(1050) == "1.1k")
    #expect(RepoStatsFormatter.compactCount(5120) == "5.1k")
    #expect(RepoStatsFormatter.compactCount(12300) == "12.3k")
    #expect(RepoStatsFormatter.compactCount(99950) == "100k")
    #expect(RepoStatsFormatter.compactCount(125_400) == "125k")
    #expect(RepoStatsFormatter.compactCount(1_000_000) == "1M")
    #expect(RepoStatsFormatter.compactCount(2_350_000) == "2.4M")
    #expect(RepoIssueCount.exact(7).formatted == "7")
    #expect(RepoIssueCount.atLeast(100).formatted == "100+")
  }

  @Test func commitParsersSanitizeControlCharactersAndEmptySubjects() {
    #expect(RepoStatsParsers.parseHeadSHA(Data("abcdef1234567\n".utf8)) == "abcdef1234567")
    #expect(RepoStatsParsers.parseHeadSHA(Data("not-a-sha\n".utf8)) == nil)
    #expect(RepoStatsParsers.parseCommitCount(Data(" 42 \n".utf8)) == 42)
    #expect(RepoStatsParsers.parseCommitCount(Data("-1\n".utf8)) == nil)

    let firstRecord = "1111111111\u{1f}1111111\u{1f}\u{1b}[31mFix\u{0007} bug\nline2"
      + "\u{1f}Ada\tLovelace\u{1f}2 hours ago\u{1e}"
    let secondRecord = "2222222222\u{1f}2222222\u{1f}\u{1f}Bob\u{1f}yesterday\u{1e}"
    let commits = RepoStatsParsers.parseCommits(Data((firstRecord + secondRecord).utf8))
    #expect(commits.count == 2)
    #expect(commits[0].shortHash == "1111111")
    #expect(commits[0].subject == "Fix bug line2")
    #expect(commits[0].author == "Ada Lovelace")
    #expect(commits[0].relativeDate == "2 hours ago")
    #expect(commits[1].subject == "(no commit message)")
  }

  @Test func issueAndOpenPRParsersValidateHttpsLinksAndLabels() throws {
    let rawIssues = """
    [
      {
        "number": 42,
        "title": "\\u001b[32mAdd\\tfilters\\nnow",
        "url": "https://github.com/example/repo/issues/42",
        "state": "OPEN",
        "labels": [
          {"name": "bug", "color": "d73a4a"},
          {"name": "ui", "color": "zzzzzz"},
          {"name": "p1", "color": "0075ca"},
          {"name": "overflow", "color": "ffffff"}
        ]
      },
      {"number": 43, "title": "Unsafe", "url": "javascript:alert(1)", "state": "OPEN", "labels": []},
      {"number": 44, "title": "HTTP", "url": "http://github.com/example/repo/issues/44", "state": "OPEN", "labels": []},
      {"number": 0, "title": "Invalid number skipped"}
    ]
    """
    let issues = try #require(RepoStatsParsers.parseIssues(Data(rawIssues.utf8)))
    #expect(issues.count == 3)
    #expect(issues[0].title == "Add filters now")
    #expect(issues[0].url?.absoluteString == "https://github.com/example/repo/issues/42")
    #expect(issues[0].labels.map(\.name) == ["bug", "ui", "p1"])
    #expect(issues[0].labels[0].colorHex == "d73a4a")
    #expect(issues[0].labels[1].colorHex == nil)
    #expect(issues[1].url == nil)
    #expect(issues[2].url == nil)
    #expect(RepoStatsParsers.parseIssueCount(Data(rawIssues.utf8), limit: 3) == .atLeast(3))
    #expect(RepoStatsParsers.parseIssueCount(Data(rawIssues.utf8), limit: 10) == .exact(3))

    let badges: [String: PullRequestBadge] = [
      "feat/a": PullRequestBadge(number: 10, state: .open, checks: .passing, url: "https://github.com/o/r/pull/10"),
      "feat/b": PullRequestBadge(number: 14, state: .draft, checks: .failing, url: "http://insecure.example/14"),
      "feat/c": PullRequestBadge(number: 9, state: .merged, url: "https://github.com/o/r/pull/9"),
      "feat/d": PullRequestBadge(number: 8, state: .closed, url: "https://github.com/o/r/pull/8"),
    ]
    let openPRs = RepoStatsParsers.openPullRequests(from: badges)
    #expect(openPRs.map(\.number) == [14, 10])
    #expect(openPRs[0].url == nil)
    #expect(openPRs[1].url?.absoluteString == "https://github.com/o/r/pull/10")
  }

  @Test func localGitReaderEnforcesSafetyFlagsAndReadsRealRepo() async throws {
    let env = LocalRepoStatsGitReader.sanitizedEnvironment(host: [
      "HOME": "/Users/test",
      "PATH": "/usr/bin:/bin",
      "GIT_DIR": "/tmp/evil-git-dir",
      "GIT_WORK_TREE": "/tmp/evil-work-tree",
    ])
    #expect(env["GIT_ALLOW_PROTOCOL"] == "")
    #expect(env["GIT_TERMINAL_PROMPT"] == "0")
    #expect(env["GIT_OPTIONAL_LOCKS"] == "0")
    #expect(env["GIT_NO_LAZY_FETCH"] == "1")
    #expect(env["GIT_DIR"] == nil)
    #expect(env["GIT_WORK_TREE"] == nil)

    let args = LocalRepoStatsGitReader.gitArguments(worktree: "/tmp/repo", subcommand: ["rev-list", "--count", "HEAD"])
    #expect(args.contains("--no-optional-locks"))
    #expect(args.contains("core.hooksPath=/dev/null"))
    #expect(args.contains("core.fsmonitor=false"))
    #expect(args.contains("submodule.recurse=false"))

    let root = URL(filePath: "/private/tmp/repostats-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)

    let reader = LocalRepoStatsGitReader()
    let sha = try #require(await reader.headSHA(worktree: fixture.main.path))
    #expect(sha.count >= 7)
    let count = try #require(await reader.commitCount(worktree: fixture.main.path))
    #expect(count >= 1)
    let commits = try #require(await reader.recentCommits(worktree: fixture.main.path, limit: 10))
    #expect(!commits.isEmpty)
    #expect(commits[0].id == sha)
  }

  @Test func repoStatsStoreCachesByHeadAndRespectsStrictGitHubOptOut() async {
    let gitStub = StubGitReader(head: "aaaaaaa1", count: 12, commits: [
      RepoCommitItem(id: "aaaaaaa1", shortHash: "aaaaaaa", subject: "Initial", author: "Dev", relativeDate: "1m ago"),
    ])
    let issueStub = StubIssueReader(count: .exact(5), issues: [
      RepoIssueItem(id: 1, number: 1, title: "Bug", url: nil, state: "OPEN", labels: []),
    ])
    let store = RepoStatsStore(gitReader: gitStub, issueReader: issueStub)

    await store.refreshCommitCount(worktreePath: "/repo/wt")
    await store.refreshCommitCount(worktreePath: "/repo/wt")
    #expect(store.commitCount(for: "/repo/wt") == 12)
    #expect(gitStub.commitCountCalls == 1)

    await store.loadRecentCommits(worktreePath: "/repo/wt")
    await store.loadRecentCommits(worktreePath: "/repo/wt")
    #expect(gitStub.recentCommitsCalls == 1)

    gitStub.update(head: "bbbbbbb2", count: 13)
    await store.refreshCommitCount(worktreePath: "/repo/wt")
    #expect(store.commitCount(for: "/repo/wt") == 13)
    #expect(gitStub.commitCountCalls == 2)

    await store.refreshOpenIssueCount(repository: "/repo", githubAllowed: false)
    await store.loadOpenIssues(repository: "/repo", githubAllowed: false)
    #expect(issueStub.countCalls == 0)
    #expect(issueStub.listCalls == 0)
    #expect(store.issueCount(for: "/repo") == nil)

    await store.loadOpenIssues(repository: "/repo", githubAllowed: true)
    #expect(issueStub.listCalls == 1)
    #expect(store.issueCount(for: "/repo") == .exact(1))

    await store.refreshOpenIssueCount(repository: "/repo", githubAllowed: false)
    #expect(store.issueCount(for: "/repo") == nil)
    #expect(store.issuesState(for: "/repo") == .idle)
    #expect(issueStub.countCalls == 0)
  }

  @Test func repoStatsPillRendersLargeCountsWithoutClipping() async throws {
    _ = NSApplication.shared
    let domain = "tamok.test.repostats-pill." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/repostats-pill-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    let fixture = try WorktreeFixture(root: root)
    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      zmxCandidates: [],
      agentDirectories: [],
      bundledHost: nil
    )
    await local.refreshRepositories()
    let workspace = Workspace(defaults: defaults, local: local)
    workspace.chooseFolder(fixture.main.path)
    await workspace.setLocalGitHubLookups(true)

    let gitStub = StubGitReader(head: "aaaaaaa1", count: 12300, commits: [])
    let issueStub = StubIssueReader(count: .atLeast(100), issues: [])
    let store = RepoStatsStore(gitReader: gitStub, issueReader: issueStub)
    await store.refreshCommitCount(worktreePath: fixture.main.path)
    await store.refreshOpenIssueCount(repository: fixture.main.path, githubAllowed: true)

    let settings = ToolbarCustomizationSettings(defaults: defaults)
    let renderer = ImageRenderer(
      content: FocusedRepoStatsPill(workspace: workspace, store: store, settings: settings)
        .padding(4)
    )
    renderer.scale = 1
    let image = try #require(renderer.cgImage)
    #expect(image.width >= 100 && image.height >= 20)
  }
}

private final nonisolated class StubGitReader: RepoStatsGitReading {
  private struct State: Sendable {
    var head: String?
    var count: Int?
    var commits: [RepoCommitItem]?
    var commitCountCalls = 0
    var recentCommitsCalls = 0
  }

  private let state: Mutex<State>

  init(head: String?, count: Int?, commits: [RepoCommitItem]?) {
    state = Mutex(State(head: head, count: count, commits: commits))
  }

  var commitCountCalls: Int {
    state.withLock { $0.commitCountCalls }
  }

  var recentCommitsCalls: Int {
    state.withLock { $0.recentCommitsCalls }
  }

  func update(head: String?, count: Int?) {
    state.withLock {
      $0.head = head
      $0.count = count
    }
  }

  func headSHA(worktree _: String) async -> String? {
    state.withLock { $0.head }
  }

  func commitCount(worktree _: String) async -> Int? {
    state.withLock {
      $0.commitCountCalls += 1
      return $0.count
    }
  }

  func recentCommits(worktree _: String, limit _: Int) async -> [RepoCommitItem]? {
    state.withLock {
      $0.recentCommitsCalls += 1
      return $0.commits
    }
  }
}

private final nonisolated class StubIssueReader: RepoStatsIssueReading {
  private struct State: Sendable {
    var count: RepoIssueCount?
    var issues: [RepoIssueItem]?
    var countCalls = 0
    var listCalls = 0
  }

  private let state: Mutex<State>

  init(count: RepoIssueCount?, issues: [RepoIssueItem]?) {
    state = Mutex(State(count: count, issues: issues))
  }

  var countCalls: Int {
    state.withLock { $0.countCalls }
  }

  var listCalls: Int {
    state.withLock { $0.listCalls }
  }

  func openIssueCount(repository _: String) async -> RepoIssueCount? {
    state.withLock {
      $0.countCalls += 1
      return $0.count
    }
  }

  func openIssues(repository _: String, limit _: Int) async -> [RepoIssueItem]? {
    state.withLock {
      $0.listCalls += 1
      return $0.issues
    }
  }
}
