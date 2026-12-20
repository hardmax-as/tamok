import AppKit
import Foundation
import SwiftUI
@testable import TamokWorkspace
import Testing

/// Built-in Mac Workspace Changes / Diff inspector tests: working tree & branch scopes,
/// binary/symlink/deletion handling, caps, untrusted-input scrubbing, and inline diff comments.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct DiffInspectorTests {
  @Test func workingTreeLoadsUnstagedStagedUntrackedDeletedBinaryAndSymlinkWithoutEscape() async throws {
    let fixture = try DiffRepoFixture.makeWorkingTree()
    defer { fixture.cleanup() }

    let store = WorktreeDiffStore()
    await store.load(root: fixture.repo.path)
    let summary = try #require(store.summary)
    #expect(summary.scope == .workingTree)
    #expect(summary.branch == "main")

    let byPath = Dictionary(uniqueKeysWithValues: summary.files.map { ($0.path, $0) })
    #expect(byPath["Sources/App.swift"]?.status == .modified)
    #expect(byPath["Sources/Staged.swift"]?.status == .added)
    #expect(byPath["Sources/Untracked.txt"]?.status == .untracked)
    #expect(byPath["Sources/Untracked.txt"]?.additions == 2)
    #expect(byPath["Removed.txt"]?.status == .deleted)
    #expect(byPath["icon.png"]?.isBinary == true)

    try await assertUnifiedDiff(store: store, file: #require(byPath["Sources/App.swift"]), added: "let value = 2")
    try await assertUnifiedDiff(
      store: store,
      file: #require(byPath["Sources/Staged.swift"]),
      added: "let staged = true"
    )
    try await assertUnifiedDiff(store: store, file: #require(byPath["Sources/Untracked.txt"]), added: "untracked one")

    // Deleted file exposes accurate old line numbers for inline commenting.
    let deletedFile = try #require(byPath["Removed.txt"])
    store.selectFile(deletedFile)
    await store.waitForSelectedDiff()
    if case let .unified(parsed) = store.selectedDiff {
      let removed = try #require(parsed.lines.first { $0.kind == .removed })
      #expect(removed.oldLine == 1)
      #expect(removed.newLine == nil)
      #expect(removed.text == "to be deleted")
    } else {
      Issue.record("expected unified diff for deleted file, got \(String(describing: store.selectedDiff))")
    }

    // Binary file is marked binary and never decoded as text.
    try store.selectFile(#require(byPath["icon.png"]))
    await store.waitForSelectedDiff()
    if case let .binary(size) = store.selectedDiff {
      #expect(size == 7)
    } else {
      Issue.record("expected binary diff, got \(String(describing: store.selectedDiff))")
    }

    // Escaping symlink shows target safely and never reads outside secret content.
    try store.selectFile(#require(byPath["escape-link"]))
    await store.waitForSelectedDiff()
    if case let .symlink(target, _, escapesRoot) = store.selectedDiff {
      #expect(escapesRoot)
      #expect(target.contains("secret.txt"))
      #expect(!target.contains("TOP_SECRET_VALUE"))
    } else {
      Issue.record("expected symlink diff, got \(String(describing: store.selectedDiff))")
    }
  }

  @Test func branchScopeComparesAgainstBaseAndShowsEmptyStateOnDefaultBranch() async throws {
    let fixture = try DiffRepoFixture.makeBranch()
    defer { fixture.cleanup() }

    // On default branch `main`, Branch scope reports a clean empty state.
    let store = WorktreeDiffStore()
    await store.setScope(.branch)
    await store.load(root: fixture.repo.path)
    #expect(store.state == .onDefaultBranch(branch: "main"))

    // Switch to feature branch with committed changes against `main`.
    #expect(DiffRepoFixture.runGit(["checkout", "-q", "feat/diff-check"], in: fixture.repo.path))
    await store.load(root: fixture.repo.path, force: true)
    let summary = try #require(store.summary)
    #expect(summary.scope == .branch)
    #expect(summary.branch == "feat/diff-check")
    #expect(summary.baseRef == "main")
    let featureFile = try #require(summary.files.first { $0.path == "Feature.swift" })
    #expect(featureFile.status == .added)
    #expect(featureFile.additions == 2)
    let renamedFile = try #require(summary.files.first { $0.path == "DOCS.md" })
    #expect(renamedFile.status == .renamed)
    #expect(renamedFile.originalPath == "README.md")

    store.selectFile(featureFile)
    await store.waitForSelectedDiff()
    if case let .unified(parsed) = store.selectedDiff {
      #expect(parsed.lines.contains { $0.kind == .added && $0.newLine == 1 && $0.text == "struct Feature {}" })
    } else {
      Issue.record("expected unified branch diff, got \(String(describing: store.selectedDiff))")
    }

    store.selectFile(renamedFile)
    await store.waitForSelectedDiff()
    if case let .unified(parsed) = store.selectedDiff {
      #expect(parsed.lines.contains { $0.kind == .meta && $0.text.contains("Renamed from README.md") })
    } else {
      Issue.record("expected rename meta line, got \(String(describing: store.selectedDiff))")
    }
  }

  @Test func nonGitFolderReturnsCleanEmptyState() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "tamok-nongit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let store = WorktreeDiffStore()
    await store.load(root: folder.path)
    #expect(store.state == .notGitRepository)
    #expect(store.summary == nil)
    #expect(store.selectedDiff == nil)
  }

  @Test func largeDiffsEnforceLineByteAndFileCountCaps() async throws {
    let fixture = try DiffRepoFixture.makeEmptyRepo()
    defer { fixture.cleanup() }

    let manyLines = (1 ... 120).map { "line \($0)" }.joined(separator: "\n") + "\n"
    try Data(manyLines.utf8).write(to: fixture.repo.appending(path: "big.txt"))
    try Data("a\n".utf8).write(to: fixture.repo.appending(path: "extra1.txt"))
    try Data("b\n".utf8).write(to: fixture.repo.appending(path: "extra2.txt"))

    let tightLimits = WorktreeDiffLimits(
      maxFiles: 2, maxDiffBytes: 256 * 1024, maxDiffLines: 25, maxLineCharacters: 200, commandTimeout: .seconds(5)
    )
    let store = WorktreeDiffStore(limits: tightLimits)
    await store.load(root: fixture.repo.path)
    let summary = try #require(store.summary)
    #expect(summary.files.count == 2)
    #expect(summary.totalFiles == 3)
    #expect(summary.truncatedFiles)

    let big = try #require(summary.files.first { $0.path == "big.txt" })
    store.selectFile(big)
    await store.waitForSelectedDiff()
    if case let .unified(parsed) = store.selectedDiff {
      #expect(parsed.truncated)
      #expect(parsed.lines.count <= 26)
      #expect(parsed.truncationNotice?.contains("Showing first") == true)
    } else {
      Issue.record("expected truncated unified diff, got \(String(describing: store.selectedDiff))")
    }

    let byteLimits = WorktreeDiffLimits(
      maxFiles: 10, maxDiffBytes: 64, maxDiffLines: 500, maxLineCharacters: 200, commandTimeout: .seconds(5)
    )
    let byteCapped = WorktreeDiffGit.readUntrackedFile(
      relativePath: "big.txt",
      resolvedRoot: WorktreeDirectoryReader.strictRealpath(fixture.repo.path) ?? fixture.repo.path,
      limits: byteLimits
    )
    if case let .unified(parsed) = byteCapped {
      #expect(parsed.truncated)
      #expect(parsed.truncationNotice?.contains("Showing first") == true)
    } else {
      Issue.record("expected byte-truncated unified diff, got \(byteCapped)")
    }
  }

  @Test func untrustedInputScrubsANSIControlsPreservesTabsAndSanitizesGitEnvironment() {
    let rawPatch = """
    diff --git a/demo.swift b/demo.swift
    --- a/demo.swift
    +++ b/demo.swift
    @@ -1,2 +1,2 @@
     \tlet kept = true
    -\u{1B}[31mold\u{1B}[0m\u{07}
    +\t\u{1B}]8;;https://evil.example\u{07}click\u{1B}]8;;\u{07}
    """
    let parsed = WorktreeDiffParser.parseUnifiedDiff(rawPatch)
    #expect(parsed.lines.count == 4)
    #expect(parsed.lines[1].text == "\tlet kept = true")
    #expect(parsed.lines[2].text == "old")
    #expect(parsed.lines[3].text == "\tclick")
    for line in parsed.lines {
      #expect(!line.text.contains("\u{1B}"))
      #expect(!line.text.contains("\u{07}"))
    }

    let polluted = [
      "PATH": "/usr/bin",
      "HOME": "/Users/test",
      "GIT_DIR": "/tmp/evil.git",
      "GIT_WORK_TREE": "/tmp/evil-tree",
      "GIT_INDEX_FILE": "/tmp/evil-index",
      "GIT_CONFIG_PARAMETERS": "'core.hooksPath=/tmp/evil'",
    ]
    let clean = WorktreeDiffGit.sanitizedEnvironment(host: polluted)
    #expect(clean["GIT_DIR"] == nil)
    #expect(clean["GIT_WORK_TREE"] == nil)
    #expect(clean["GIT_INDEX_FILE"] == nil)
    #expect(clean["GIT_CONFIG_PARAMETERS"] == nil)
    #expect(clean["GIT_LITERAL_PATHSPECS"] == "1")
    #expect(clean["GIT_TERMINAL_PROMPT"] == "0")
    #expect(clean["GIT_OPTIONAL_LOCKS"] == "0")
    #expect(clean["PATH"] == "/usr/bin")
  }

  @Test func clickingDiffLineStagesCommentIntoSharedReviewTrayAndOpenDiffJumpsPanel() async throws {
    let fixture = try DiffRepoFixture.makeWorkingTree()
    defer { fixture.cleanup() }

    let inspector = WorkspaceInspector()
    inspector.openDiff(for: "Sources/App.swift")
    #expect(inspector.panel == .changes)
    #expect(inspector.diffStore.scope == .workingTree)

    await inspector.diffStore.load(root: fixture.repo.path)
    await inspector.diffStore.waitForSelectedDiff()
    #expect(inspector.diffStore.selectedPath == "Sources/App.swift")

    if case let .unified(parsed) = inspector.diffStore.selectedDiff {
      let added = try #require(parsed.lines.first { $0.kind == .added })
      let target = try #require(added.commentTarget(for: "Sources/App.swift"))
      #expect(target.path == "Sources/App.swift")
      #expect(target.line == added.newLine)
      #expect(target.snippet == "+ \(added.text)")

      let staged = InspectorDiffComment(path: target.path, startLine: target.line, body: "Handle nil cleanly")
      #expect(inspector.reviewTray.add(staged))
      #expect(inspector.reviewTray.count == 1)
      #expect(inspector.reviewTray.formattedNotes().contains("Sources/App.swift:\(added.newLine ?? 0)"))
      #expect(!inspector.reviewTray.terminalInsertionPayload(bracketedPaste: false).contains("\n"))
    } else {
      Issue.record("expected unified diff for Sources/App.swift")
    }

    let workspace = Workspace(inspector: inspector)
    for backdrop in WorkspaceBackdrop.allCases {
      let view = NSHostingView(
        rootView: DiffInspectorView(workspace: workspace) {}
          .preferredColorScheme(backdrop.colorScheme)
      )
      view.frame = NSRect(x: 0, y: 0, width: WorkspaceInspectorPanel.changes.panelWidth, height: 500)
      view.layoutSubtreeIfNeeded()
      #expect(view.fittingSize.height > 0)
    }
  }

  private func assertUnifiedDiff(
    store: WorktreeDiffStore,
    file: WorktreeDiffFile,
    added expected: String
  ) async throws {
    store.selectFile(file)
    await store.waitForSelectedDiff()
    if case let .unified(parsed) = store.selectedDiff {
      #expect(parsed.lines.contains { $0.kind == .added && $0.text == expected })
    } else {
      Issue.record("expected unified diff for \(file.path), got \(String(describing: store.selectedDiff))")
    }
  }
}

struct DiffRepoFixture {
  let base: URL
  let repo: URL

  func cleanup() {
    try? FileManager.default.removeItem(at: base)
  }

  static func makeEmptyRepo() throws -> Self {
    let base = FileManager.default.temporaryDirectory.appending(path: "tamok-diff-\(UUID().uuidString)")
    let repo = base.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try initRepo(at: repo)
    return Self(base: base, repo: repo)
  }

  static func makeWorkingTree() throws -> Self {
    let base = FileManager.default.temporaryDirectory.appending(path: "tamok-diff-\(UUID().uuidString)")
    let repo = base.appending(path: "repo")
    let outside = base.appending(path: "outside")
    try FileManager.default.createDirectory(at: repo.appending(path: "Sources"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try initRepo(at: repo)

    try Data("let value = 1\n".utf8).write(to: repo.appending(path: "Sources/App.swift"))
    try Data("to be deleted\n".utf8).write(to: repo.appending(path: "Removed.txt"))
    #expect(runGit(["add", "Sources/App.swift", "Removed.txt"], in: repo.path))
    #expect(runGit(["-c", "commit.gpgsign=false", "commit", "-q", "-m", "seed"], in: repo.path))

    try Data("let value = 2\n".utf8).write(to: repo.appending(path: "Sources/App.swift"))
    try Data("let staged = true\n".utf8).write(to: repo.appending(path: "Sources/Staged.swift"))
    #expect(runGit(["add", "Sources/Staged.swift"], in: repo.path))
    try Data("untracked one\nuntracked two\n".utf8).write(to: repo.appending(path: "Sources/Untracked.txt"))
    try FileManager.default.removeItem(at: repo.appending(path: "Removed.txt"))
    try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0D, 0x0A]).write(to: repo.appending(path: "icon.png"))
    try Data("TOP_SECRET_VALUE\n".utf8).write(to: outside.appending(path: "secret.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: repo.appending(path: "escape-link").path,
      withDestinationPath: outside.appending(path: "secret.txt").path
    )
    return Self(base: base, repo: repo)
  }

  static func makeBranch() throws -> Self {
    let fixture = try makeEmptyRepo()
    #expect(runGit(["checkout", "-q", "-b", "feat/diff-check"], in: fixture.repo.path))
    try Data("struct Feature {}\nlet ready = true\n".utf8).write(to: fixture.repo.appending(path: "Feature.swift"))
    #expect(runGit(["mv", "README.md", "DOCS.md"], in: fixture.repo.path))
    #expect(runGit(["add", "Feature.swift"], in: fixture.repo.path))
    #expect(runGit(
      ["-c", "commit.gpgsign=false", "commit", "-q", "-m", "add feature and rename"],
      in: fixture.repo.path
    ))
    #expect(runGit(["checkout", "-q", "main"], in: fixture.repo.path))
    return fixture
  }

  private static func initRepo(at repo: URL) throws {
    #expect(runGit(["init", "-q", "-b", "main"], in: repo.path))
    #expect(runGit(["config", "user.email", "test@example.com"], in: repo.path))
    #expect(runGit(["config", "user.name", "Test"], in: repo.path))
    try Data("README\n".utf8).write(to: repo.appending(path: "README.md"))
    #expect(runGit(["add", "README.md"], in: repo.path))
    #expect(runGit(["-c", "commit.gpgsign=false", "commit", "-q", "-m", "initial"], in: repo.path))
  }

  static func runGit(_ arguments: [String], in directory: String) -> Bool {
    WorktreeDiffGit.run(
      root: directory,
      arguments: arguments,
      options: .init(timeout: .seconds(5), maxBytes: 65536)
    ) != nil
  }
}
