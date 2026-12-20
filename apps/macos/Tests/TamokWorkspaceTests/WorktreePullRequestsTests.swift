import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// PR state and checks on every checkout row (TAM-157): one `gh pr list` per repository, gated by the host's
/// `githubLookups`, with a fake provider standing in for gh.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorktreePullRequestsTests {
  // MARK: - gh pr list output

  /// Shaped like `gh pr list --state all --json ...` (scrubbed): newest first, check runs and commit statuses.
  static let listing = Data(#"""
  [
    {"number": 12, "title": "Open, check run passed", "state": "OPEN", "isDraft": false,
     "headRefName": "feat/passing", "isCrossRepository": false, "url": "https://github.com/example/app/pull/12",
     "statusCheckRollup": [{"__typename": "CheckRun", "name": "swift", "status": "COMPLETED",
                            "conclusion": "SUCCESS"},
                           {"__typename": "CheckRun", "name": "Proof", "status": "COMPLETED",
                            "conclusion": "SKIPPED"}]},
    {"number": 11, "title": "Open, local CI still running", "state": "OPEN", "isDraft": false,
     "headRefName": "feat/running", "isCrossRepository": false, "url": "https://github.com/example/app/pull/11",
     "statusCheckRollup": [{"__typename": "StatusContext", "context": "local-ci", "state": "PENDING"}]},
    {"number": 10, "title": "Open, local CI failed", "state": "OPEN", "isDraft": false,
     "headRefName": "fix/failing", "isCrossRepository": false, "url": "https://github.com/example/app/pull/10",
     "statusCheckRollup": [{"__typename": "StatusContext", "context": "local-ci", "state": "SUCCESS"},
                           {"__typename": "StatusContext", "context": "local-ci-ios", "state": "FAILURE"}]},
    {"number": 9, "title": "Merged with local CI", "state": "MERGED", "isDraft": false,
     "headRefName": "feat/merged", "isCrossRepository": false, "url": "https://github.com/example/app/pull/9",
     "statusCheckRollup": [{"__typename": "StatusContext", "context": "local-ci", "state": "SUCCESS"}]},
    {"number": 8, "title": "Closed draft", "state": "CLOSED", "isDraft": true,
     "headRefName": "spike/closed", "isCrossRepository": false, "url": "https://github.com/example/app/pull/8",
     "statusCheckRollup": []},
    {"number": 7, "title": "Draft without checks", "state": "OPEN", "isDraft": true,
     "headRefName": "feat/draft", "isCrossRepository": false, "url": "javascript:alert(1)",
     "statusCheckRollup": []},
    {"number": 6, "title": "From a fork", "state": "OPEN", "isDraft": false,
     "headRefName": "feat/merged", "isCrossRepository": true, "url": "https://github.com/example/app/pull/6",
     "statusCheckRollup": []},
    {"number": 5, "title": "Earlier PR from a reused branch", "state": "MERGED", "isDraft": false,
     "headRefName": "feat/running", "isCrossRepository": false, "url": "https://github.com/example/app/pull/5",
     "statusCheckRollup": []},
    {"number": 4, "title": "Older merged PR, same branch", "state": "MERGED", "isDraft": false,
     "headRefName": "feat/merged", "isCrossRepository": false, "url": "https://github.com/example/app/pull/4",
     "statusCheckRollup": []},
    {"number": 3, "title": "Missing branch", "state": "OPEN", "isCrossRepository": false}
  ]
  """#.utf8)

  @Test func listingMapsEveryStateAndCheckByHeadBranch() throws {
    let badges = try #require(PullRequestList.parse(Self.listing))
    #expect(Set(badges.keys) == [
      "feat/passing", "feat/running", "fix/failing", "feat/merged", "spike/closed", "feat/draft",
    ])
    #expect(badges["feat/passing"]?.state == .open)
    #expect(badges["feat/passing"]?.checks == .passing)
    #expect(badges["feat/passing"]?.title == "Open, check run passed")
    #expect(badges["feat/passing"]?.url == "https://github.com/example/app/pull/12")
    // Commit statuses alone (local CI, no GitHub Actions) still give green, yellow and red.
    #expect(badges["feat/running"]?.checks == .pending)
    #expect(badges["fix/failing"]?.checks == .failing)
    #expect(badges["feat/merged"]?.state == .merged)
    #expect(badges["feat/merged"]?.checks == .passing)
    #expect(badges["spike/closed"]?.state == .closed)
    #expect(badges["spike/closed"]?.checks == nil)
    #expect(badges["feat/draft"]?.state == .draft)
    #expect(badges["feat/draft"]?.url == nil)
  }

  @Test func forksDoNotClaimALocalBranchAndOpenPRsWinOverOlderOnes() throws {
    let badges = try #require(PullRequestList.parse(Self.listing))
    // #6 comes from a fork with the same branch name; #4 is an older merged PR from the same branch.
    #expect(badges["feat/merged"]?.number == 9)
    // #5 merged earlier from a branch that now has the open #11.
    #expect(badges["feat/running"]?.number == 11)
  }

  @Test func outputThatIsNotAListIsAFailure() {
    #expect(PullRequestList.parse(Data("not json".utf8)) == nil)
    #expect(PullRequestList.parse(Data(#"{"number": 1}"#.utf8)) == nil)
    #expect(PullRequestList.parse(Data("[]".utf8)) == [:])
  }

  @Test func titlesLoseControlCharacters() throws {
    let data = Data(#"""
    [{"number": 2, "title": "Fix \u001b[31mred\u001b[0m", "state": "OPEN", "headRefName": "fix/x"}]
    """#.utf8)
    let badge = try #require(PullRequestList.parse(data)?["fix/x"])
    #expect(badge.title?.contains("\u{1B}") == false)
  }

  // MARK: - One lookup per repository, refresh and backoff

  @Test func oneLookupPerRepositoryAndSameNamedBranchesStayApart() async {
    let fake = FakeLookup()
    fake.answers["/dev/app"] = [["feat/x": PullRequestBadge(number: 1, state: .open, checks: .passing)]]
    fake.answers["/dev/tool"] = [["feat/x": PullRequestBadge(number: 2, state: .merged)]]
    let store = WorktreePullRequests(lookup: fake)
    await store.refresh(repositories: ["/dev/app", "/dev/tool"])
    #expect(fake.calls.sorted() == ["/dev/app", "/dev/tool"])
    #expect(store.badge(repository: "/dev/app", branch: "feat/x")?.number == 1)
    #expect(store.badge(repository: "/dev/tool", branch: "feat/x")?.number == 2)
    #expect(store.badge(repository: "/dev/app", branch: "feat/other") == nil)
    #expect(store.badge(repository: "/dev/app", branch: nil) == nil)
  }

  @Test func defaultBranchesNeverShowABadge() async {
    let fake = FakeLookup()
    fake.answers["/dev/app"] = [["main": PullRequestBadge(number: 1, state: .open)]]
    let store = WorktreePullRequests(lookup: fake)
    await store.refresh(repositories: ["/dev/app"])
    #expect(store.badge(repository: "/dev/app", branch: "main") == nil)
  }

  @Test func refreshWaitsForTheIntervalAndActivationForItsShorterOne() async {
    let clock = TestClock()
    let fake = FakeLookup()
    fake.answers["/dev/app"] = Array(repeating: [:], count: 3)
    let store = WorktreePullRequests(lookup: fake, now: clock.read)
    await store.refresh(repositories: ["/dev/app"])
    clock.advance(10)
    await store.refresh(repositories: ["/dev/app"], activation: true)
    #expect(fake.calls.count == 1)
    clock.advance(WorktreePullRequests.activationInterval)
    await store.refresh(repositories: ["/dev/app"])
    #expect(fake.calls.count == 1)
    await store.refresh(repositories: ["/dev/app"], activation: true)
    #expect(fake.calls.count == 2)
    clock.advance(WorktreePullRequests.interval)
    await store.refresh(repositories: ["/dev/app"])
    #expect(fake.calls.count == 3)
  }

  @Test func failuresBackOffAndKeepTheLastBadges() async {
    let clock = TestClock()
    let fake = FakeLookup()
    let badge = PullRequestBadge(number: 4, state: .open, checks: .pending)
    fake.answers["/dev/app"] = [["feat/x": badge], nil, nil, ["feat/x": PullRequestBadge(number: 4, state: .merged)]]
    let store = WorktreePullRequests(lookup: fake, now: clock.read)
    await store.refresh(repositories: ["/dev/app"])
    clock.advance(WorktreePullRequests.interval)
    await store.refresh(repositories: ["/dev/app"])
    #expect(fake.calls.count == 2)
    #expect(store.badge(repository: "/dev/app", branch: "feat/x") == badge)

    // First failure waits 4 minutes, even when the window becomes active.
    clock.advance(WorktreePullRequests.interval * 2 - 1)
    await store.refresh(repositories: ["/dev/app"], activation: true)
    #expect(fake.calls.count == 2)
    clock.advance(1)
    await store.refresh(repositories: ["/dev/app"])
    #expect(fake.calls.count == 3)
    // Second failure waits 8 minutes; the cap is 15.
    clock.advance(WorktreePullRequests.interval * 4 - 1)
    await store.refresh(repositories: ["/dev/app"])
    #expect(fake.calls.count == 3)
    clock.advance(1)
    await store.refresh(repositories: ["/dev/app"])
    #expect(fake.calls.count == 4)
    #expect(store.badge(repository: "/dev/app", branch: "feat/x")?.state == .merged)
  }

  @Test func clearingDropsBadgesAndAnswersStillOnTheirWay() async {
    let fake = FakeLookup()
    fake.answers["/dev/app"] = [["feat/x": PullRequestBadge(number: 1, state: .open)]]
    let store = WorktreePullRequests(lookup: fake)
    fake.onLookup = { store.clear() }
    await store.refresh(repositories: ["/dev/app"])
    #expect(store.badges.isEmpty)
    fake.onLookup = nil
    fake.answers["/dev/app"] = [["feat/x": PullRequestBadge(number: 1, state: .open)]]
    await store.refresh(repositories: ["/dev/app"])
    #expect(store.badge(repository: "/dev/app", branch: "feat/x")?.number == 1)
    store.clear()
    #expect(store.badges.isEmpty)
  }

  @Test func repositoriesThatLeaveTheSidebarLoseTheirBadges() async {
    let fake = FakeLookup()
    fake.answers["/dev/app"] = [["feat/x": PullRequestBadge(number: 1, state: .open)]]
    fake.answers["/dev/tool"] = [["feat/y": PullRequestBadge(number: 2, state: .open)]]
    let store = WorktreePullRequests(lookup: fake)
    await store.refresh(repositories: ["/dev/app", "/dev/tool"])
    await store.refresh(repositories: ["/dev/app"])
    #expect(store.badges.keys.sorted() == ["/dev/app"])
  }

  @Test func withoutGhNothingRuns() async {
    let store = WorktreePullRequests(lookup: nil)
    await store.refresh(repositories: ["/dev/app"])
    #expect(store.badges.isEmpty && !store.canLookUp)
  }
}
