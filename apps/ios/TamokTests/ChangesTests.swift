import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UIKit

/// A client that records the Changes tab's calls and answers like a host, through the store.
final class ChangesRecordingClient: HostClient {
  enum Call: Equatable {
    case readChanges(String)
    case readDiff(String, String)
    case commit(String, [String], Bool)
    case commitFiles(String, [CommitFile], Bool)
    case push(Bool)
    case readBranchDiff(String)
  }

  let store: HostStore
  private(set) var calls: [Call] = []
  var nextError: ConnectionError?
  /// What the host sends after a successful commit, before its result, as a real host does.
  var afterCommit: WorktreeChanges?
  /// Runs while the host works on a commit.
  var duringCommit: (() async -> Void)?

  init(store: HostStore) {
    self.store = store
  }

  func subscribe(sessionId _: String) async {}
  func unsubscribe(sessionId _: String) async {}
  func sendText(_: String, sessionId _: String) async throws(ConnectionError) {}
  func sendKey(_: TerminalKey, sessionId _: String) async throws(ConnectionError) {}
  func answer(permissionId _: String, decision _: PermissionDecision, sessionId _: String)
    async throws(ConnectionError) {}
  func refresh() async {}
  func reconnect() async {}
  func readSubagent(sessionId _: String, subagentId _: String) async throws(ConnectionError) {}

  func readChanges(sessionId: String) async throws(ConnectionError) {
    calls.append(.readChanges(sessionId))
    try failIfNeeded()
  }

  func readDiff(sessionId: String, path: String) async throws(ConnectionError) {
    calls.append(.readDiff(sessionId, path))
    try failIfNeeded()
  }

  func readBranchDiff(sessionId: String) async throws(ConnectionError) {
    calls.append(.readBranchDiff(sessionId))
    try failIfNeeded()
  }

  func commit(sessionId _: String, message: String, paths: [String], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  {
    calls.append(.commit(message, paths, confirmDefaultBranch))
    try failIfNeeded()
    await duringCommit?()
  }

  func commit(sessionId _: String, message: String, files: [CommitFile], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  {
    calls.append(.commitFiles(message, files, confirmDefaultBranch))
    try failIfNeeded()
    await duringCommit?()
    if let afterCommit {
      store.apply(.changes(afterCommit))
    }
  }

  func push(sessionId _: String, confirmDefaultBranch: Bool) async throws(ConnectionError) {
    calls.append(.push(confirmDefaultBranch))
    try failIfNeeded()
  }

  private func failIfNeeded() throws(ConnectionError) {
    if let error = nextError {
      nextError = nil
      throw error
    }
  }
}

/// The Changes tab in the app (TAM-23): ticking, the commit box's rules and the second confirmation on the
/// default branch, and the style texts.
@Suite(.timeLimit(.minutes(5)))
struct ChangesModelTests {
  struct Harness {
    let model: ChangesModel
    let store: HostStore
    let client: ChangesRecordingClient
  }

  func make(branch: String = "feat/x", isDefault: Bool = false, conflicted: Bool = false, live: Bool = true)
    -> Harness
  {
    let store = HostStore()
    store.setConnection(live ? .live : .reconnecting(since: Date(), attempt: 1))
    store.apply(.changes(WorktreeChanges(
      sessionId: "s1", branch: branch, upstream: BranchComparison(ref: "origin/\(branch)", ahead: 1, behind: 0),
      isDefaultBranch: isDefault, conflicted: conflicted,
      files: [
        ChangedFile(path: "a.swift", status: .modified),
        ChangedFile(path: "b.swift", status: .untracked),
        ChangedFile(path: "c.swift", status: .deleted),
      ],
      capturedAt: Date()
    )))
    let client = ChangesRecordingClient(store: store)
    return Harness(model: ChangesModel(sessionId: "s1", store: store, client: client), store: store, client: client)
  }

  @Test func nothingIsTickedUntilTheUserTicksAndCommitSendsExactlyTheTicked() async {
    let harness = make()
    let model = harness.model
    #expect(model.tickedPaths.isEmpty)
    model.message = "fix: things"
    #expect(!model.canCommit, "no file ticked")
    model.toggle("c.swift")
    model.toggle("a.swift")
    #expect(model.tickedPaths == ["a.swift", "c.swift"], "in list order")
    #expect(model.canCommit)
    await model.requestCommit()
    #expect(harness.client.calls == [.commit("fix: things", ["a.swift", "c.swift"], false)])
    #expect(model.message.isEmpty)
    #expect(model.tickedPaths.isEmpty)
    #expect(model.lastResult == "Committed 2 files")
  }

  @Test func commitNeedsAMessageALiveHostAndNoConflicts() {
    var harness = make()
    harness.model.toggle("a.swift")
    harness.model.message = "   "
    #expect(!harness.model.canCommit)
    harness = make(live: false)
    harness.model.toggle("a.swift")
    harness.model.message = "m"
    #expect(!harness.model.canCommit)
    #expect(!harness.model.canPush)
    harness = make(conflicted: true)
    harness.model.toggle("a.swift")
    harness.model.message = "m"
    #expect(!harness.model.canCommit)
    #expect(!harness.model.canPush)
  }

  @Test func theDefaultBranchAsksASecondTimeForCommitAndPush() async {
    let harness = make(branch: "main", isDefault: true)
    let model = harness.model
    model.toggle("a.swift")
    model.message = "m"
    await model.requestCommit()
    #expect(harness.client.calls.isEmpty, "nothing is sent before the second confirmation")
    #expect(model.confirmation == .commit)
    await model.confirm(.commit)
    #expect(harness.client.calls == [.commit("m", ["a.swift"], true)])

    await model.requestPush()
    #expect(model.confirmation == .push)
    #expect(harness.client.calls.count == 1)
    await model.confirm(.push)
    #expect(harness.client.calls.last == .push(true))
  }

  @Test func tickAllAndStaleTicksArePruned() async {
    let harness = make()
    harness.model.toggleAll()
    #expect(harness.model.allTicked)
    harness.model.toggleAll()
    #expect(harness.model.tickedPaths.isEmpty)
    harness.model.toggle("b.swift")
    harness.store.apply(.changes(WorktreeChanges(
      sessionId: "s1", branch: "feat/x", files: [ChangedFile(path: "a.swift", status: .modified)], capturedAt: Date()
    )))
    await harness.model.load()
    #expect(harness.model.tickedPaths.isEmpty, "b.swift is no longer listed")
    #expect(harness.client.calls == [.readChanges("s1")])
  }

  @Test func errorsKeepTheMessageAndTicks() async {
    let harness = make()
    harness.model.toggle("a.swift")
    harness.model.message = "m"
    harness.client.nextError = .server(WireError(code: .refused, message: "This worktree has conflicts."))
    await harness.model.requestCommit()
    #expect(harness.model.errorMessage == "This worktree has conflicts.")
    #expect(harness.model.message == "m")
    #expect(harness.model.tickedPaths == ["a.swift"])
    harness.client.nextError = .server(WireError(code: .notSupported, message: "This host does not know that command."))
    await harness.model.load()
    #expect(harness.model.errorMessage == "This host can't show changes yet. Update tamok-host on the Mac.")
    harness.client.nextError = .server(WireError(code: .adapterFailed, message: "git took too long and was stopped."))
    await harness.model.load()
    #expect(harness.model.errorMessage == "git took too long and was stopped.", "not about a terminal")
  }

  @Test func aRefreshThatFailsDuringACommitDoesNotLookLikeAFailedCommit() async {
    let harness = make()
    harness.model.toggle("a.swift")
    harness.model.message = "m"
    harness.client.nextError = .timeout
    await harness.model.load()
    #expect(harness.model.errorMessage != nil, "an earlier refresh failed")
    var shown: String?
    harness.client.duringCommit = {
      harness.client.nextError = .timeout
      await harness.model.load()
      shown = harness.model.errorMessage
      #expect(harness.model.isCommitting)
    }
    await harness.model.requestCommit()
    #expect(shown == nil, "tapping Commit clears the old error, and the commit is still running")
    #expect(harness.model.lastResult == "Committed 1 file")

    harness.client.nextError = .timeout
    await harness.model.load()
    #expect(harness.model.errorMessage == ConnectionError.timeout.message, "a refresh on its own still says so")
  }

  @Test func styleTexts() {
    #expect(ChangesStyle.comparison(BranchComparison(ref: "origin/main", ahead: 2, behind: 1)) == "↑2 ↓1 origin/main")
    #expect(ChangesStyle.comparison(BranchComparison(ref: "origin/x", ahead: 0, behind: 0)) == "level with origin/x")
    let changes = WorktreeChanges(
      sessionId: "s", branch: "b", files: [ChangedFile(path: "a", status: .added, additions: 12, deletions: 3)],
      totalFiles: 400, capturedAt: Date()
    )
    #expect(ChangesStyle.dirty(changes) == "1 of 400 changed files shown")
    #expect(ChangesStyle.counts(changes.files[0]) == "+12 −3")
    let all: [ChangedFile.Status] = [
      .modified, .added, .deleted, .renamed, .copied, .typeChanged, .untracked, .conflicted, .unknown,
    ]
    #expect(Set(all.map(ChangesStyle.letter)).count == all.count)
    #expect(ChangesStyle.blockReason(changes) == nil)
  }
}

/// Cheap syntax highlighting for diffs, and that its colours stay readable on the added and removed line tints.
@Suite(.timeLimit(.minutes(5)))
struct DiffHighlighterTests {
  @Test func tokenisesCommentsStringsNumbersAndKeywords() throws {
    let swift = try #require(DiffHighlighter(path: "Sources/Parser.swift"))
    let tokens = swift.tokens("let name = \"a \\\" b\" + 42 // note")
    #expect(tokens.map(\.0) == [.keyword, .plain, .string, .plain, .number, .plain, .comment])
    #expect(tokens.map { String($0.1) } == ["let", " name = ", "\"a \\\" b\"", " + ", "42", " ", "// note"])
    let python = try #require(DiffHighlighter(path: "tool.py"))
    #expect(python.tokens("def f(): # hi").last?.0 == .comment)
    #expect(DiffHighlighter(path: "README.md") == nil, "unknown files stay plain")
    let long = String(repeating: "let ", count: 200)
    #expect(swift.tokens(long).count == 1, "long lines are not highlighted")
    #expect(swift.tokens("\"never closed").map(\.0) == [.string])
  }

  @Test(arguments: Fjellglass.Mood.allCases)
  func syntaxColoursStayReadableOnTheLineTints(mood: Fjellglass.Mood) {
    let page = PaletteContrastTests.rgb(.page, mood)
    for (tint, opacity) in [(Palette.Token.working, FileDiffView.addedTint), (.failed, FileDiffView.removedTint)] {
      let line = PaletteContrastTests.over(PaletteContrastTests.rgb(tint, mood), opacity, page)
      for token in [DiffHighlighter.Token.keyword, .string, .comment, .number] {
        let color = DiffHighlighter.color(token) ?? .ink
        let ratio = PaletteContrastTests.contrast(PaletteContrastTests.rgb(color, mood), line)
        #expect(ratio >= 4.5, "\(color.rawValue) on \(tint.rawValue) tint in \(mood.rawValue): \(ratio)")
      }
      for token in [Palette.Token.ink, .inkTertiary] {
        #expect(PaletteContrastTests.contrast(PaletteContrastTests.rgb(token, mood), line) >= 4.5)
      }
    }
  }
}
