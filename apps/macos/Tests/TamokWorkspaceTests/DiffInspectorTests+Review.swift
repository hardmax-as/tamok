import AppKit
import Foundation
import SwiftUI
@testable import TamokWorkspace
import Testing

/// Rich review features of the Changes inspector: syntax highlighting, split pairing, find, hunk
/// navigation, reviewed tracking, per-file actions and inline pinned comments.
extension DiffInspectorTests {
  @Test func highlighterRecognisesEveryListedLanguageAndRoundTripsText() {
    let paths: [String: MacDiffHighlighter.Language] = [
      "App.swift": .swift, "web/index.tsx": .typescript, "server.js": .typescript, "build.zig": .zig,
      "src/lib.rs": .rust, "tool.py": .python, "main.go": .go, "package.json": .json, "README.md": .markdown,
      "scripts/lint.sh": .shell, "site.css": .css, "index.html": .html,
    ]
    for (path, language) in paths {
      #expect(MacDiffHighlighter(path: path)?.language == language, "\(path)")
    }
    #expect(MacDiffHighlighter(path: "notes.txt") == nil)
    #expect(MacDiffHighlighter(path: "Makefile") == nil)

    let lines = [
      "let x = \"a\\\"b\" // done", "const t = `x${y}`; /* c */ return 1", "pub fn main() !void {}",
      "def f(x): # hi", "echo \"$HOME\" ${PATH}", "# Title", "<a href=\"x\"><!-- c --></a>", "",
    ]
    for language in MacDiffHighlighter.Language.allCases {
      for line in lines {
        let runs = MacDiffHighlighter(language: language).runs(line)
        #expect(runs.map { String($0.text) }.joined() == line, "\(language) must keep every character")
      }
    }
  }

  @Test func highlighterClassifiesTokensPerLanguage() {
    func tokens(_ language: MacDiffHighlighter.Language, _ line: String) -> [String: MacDiffHighlighter.Token] {
      var result: [String: MacDiffHighlighter.Token] = [:]
      for run in MacDiffHighlighter(language: language).runs(line) {
        result[String(run.text).trimmingCharacters(in: .whitespaces)] = run.token
      }
      return result
    }
    let swift = tokens(.swift, "guard let View = 42 else { \"s\" } // why")
    #expect(swift["guard"] == .keyword)
    #expect(swift["View"] == .type)
    #expect(swift["42"] == .number)
    #expect(swift["\"s\""] == .string)
    #expect(swift["// why"] == .comment)
    #expect(tokens(.python, "x = 1  # note")["# note"] == .comment)
    #expect(tokens(.shell, "echo $HOME")["$HOME"] == .attribute)
    #expect(tokens(.zig, "comptime var")["comptime"] == .keyword)
    #expect(tokens(.rust, "impl Foo")["impl"] == .keyword)
    #expect(tokens(.go, "func main")["func"] == .keyword)
    #expect(tokens(.json, "\"k\": true")["true"] == .keyword)
    #expect(tokens(.css, "a { color: red } /* c */")["/* c */"] == .comment)
    #expect(tokens(.markdown, "## Heading")["## Heading"] == .heading)
    #expect(tokens(.markdown, "use `code` here")["`code`"] == .string)
    let html = tokens(.html, "<div class=\"x\"><!-- note -->")
    #expect(html["<div"] == .tag)
    #expect(html["class"] == .attribute)
    #expect(html["\"x\""] == .string)
    #expect(html["<!-- note -->"] == .comment)

    let long = String(repeating: "let ", count: 200)
    #expect(MacDiffHighlighter(language: .swift).runs(long) == [.init(token: .plain, text: Substring(long))])
    for token in [MacDiffHighlighter.Token.keyword, .string, .comment, .number, .type, .tag, .attribute, .heading] {
      #expect(MacDiffSyntaxPalette.color(token, colorScheme: .dark) != MacDiffSyntaxPalette.color(
        token,
        colorScheme: .light
      ))
    }
    #expect(MacDiffSyntaxPalette.color(.plain, colorScheme: .dark) == nil)
  }

  @Test func splitPairingMatchesRemovedAndAddedRunsSideBySide() {
    let lines = Self.sampleLines
    let rows = SplitDiffPairing.rows(lines)
    #expect(rows.count == 6)
    #expect(rows[0].header?.kind == .hunk)
    #expect(rows[1].left?.text == "same" && rows[1].right?.text == "same")
    #expect(rows[2].left?.text == "old a" && rows[2].right?.text == "new a")
    #expect(rows[3].left?.text == "old b" && rows[3].right == nil)
    #expect(rows[4].header?.kind == .hunk)
    #expect(rows[5].left == nil && rows[5].right?.text == "only new")
    #expect(Set(rows.map(\.id)).count == rows.count, "row IDs stay unique for ScrollViewReader")
    #expect(UnifiedDiffPane.splitRowID(containing: 4, in: lines) == 2)
  }

  @Test func findAndHunkNavigationWrapAround() {
    let lines = Self.sampleLines
    #expect(DiffFind.matches("OLD", in: lines) == [2, 3])
    #expect(DiffFind.matches("", in: lines).isEmpty)
    #expect(DiffFind.step(from: nil, count: 2, forward: true) == 0)
    #expect(DiffFind.step(from: 1, count: 2, forward: true) == 0)
    #expect(DiffFind.step(from: 0, count: 2, forward: false) == 1)
    #expect(DiffFind.step(from: nil, count: 0, forward: true) == nil)

    let hunks = DiffHunkNavigation.hunkIDs(lines)
    #expect(hunks == [0, 5])
    #expect(DiffHunkNavigation.target(from: nil, hunks: hunks, forward: true) == 0)
    #expect(DiffHunkNavigation.target(from: 2, hunks: hunks, forward: true) == 5)
    #expect(DiffHunkNavigation.target(from: 5, hunks: hunks, forward: true) == 0)
    #expect(DiffHunkNavigation.target(from: 2, hunks: hunks, forward: false) == 0)
    #expect(DiffHunkNavigation.target(from: 0, hunks: hunks, forward: false) == 5)
    #expect(DiffHunkNavigation.target(from: 0, hunks: [], forward: true) == nil)
  }

  @Test func reviewedMarksCountAndClearWhenTheFileChangesAgain() async throws {
    let fixture = try DiffRepoFixture.makeWorkingTree()
    defer { fixture.cleanup() }
    let store = WorktreeDiffStore()
    await store.load(root: fixture.repo.path)
    let app = try #require(store.summary?.files.first { $0.path == "Sources/App.swift" })
    #expect(store.reviewedCount == 0)
    store.toggleReviewed(app)
    #expect(store.isReviewed(app))
    #expect(store.reviewedCount == 1)

    await store.refresh()
    #expect(store.reviewedCount == 1, "an unchanged file stays reviewed across refreshes")

    try Data("let value = 3\nlet more = true\n".utf8).write(to: fixture.repo.appending(path: "Sources/App.swift"))
    await store.refresh()
    #expect(store.reviewedCount == 0, "a new edit clears the reviewed mark")

    let edited = try #require(store.summary?.files.first { $0.path == "Sources/App.swift" })
    store.toggleReviewed(edited)
    store.toggleReviewed(edited)
    #expect(!store.isReviewed(edited))
  }

  @Test func perFileStageUnstageAndDiscardRunOnlyTheRequestedAction() async throws {
    let fixture = try DiffRepoFixture.makeWorkingTree()
    defer { fixture.cleanup() }
    let store = WorktreeDiffStore()
    await store.load(root: fixture.repo.path)
    func file(_ path: String) throws -> WorktreeDiffFile {
      try #require(store.summary?.files.first { $0.path == path })
    }

    let untracked = try file("Sources/Untracked.txt")
    #expect(WorktreeDiffFileActions.available(for: untracked) == [.stage, .discard])
    #expect(await store.perform(.stage, on: untracked))
    #expect(try file("Sources/Untracked.txt").isStaged)

    #expect(try await store.perform(.unstage, on: file("Sources/Untracked.txt")))
    #expect(try file("Sources/Untracked.txt").status == .untracked)

    #expect(try await store.perform(.discard, on: file("Sources/App.swift")))
    let restored = try String(contentsOf: fixture.repo.appending(path: "Sources/App.swift"), encoding: .utf8)
    #expect(restored == "let value = 1\n")
    #expect(store.summary?.files.contains { $0.path == "Sources/App.swift" } == false)

    #expect(try await store.perform(.discard, on: file("Sources/Untracked.txt")))
    #expect(!FileManager.default.fileExists(atPath: fixture.repo.appending(path: "Sources/Untracked.txt").path))
    #expect(FileManager.default.fileExists(atPath: fixture.repo.appending(path: "Sources/Staged.swift").path))

    let renamed = WorktreeDiffFile(
      path: "New.swift", displayPath: "New.swift", originalPath: "Old.swift", displayOriginalPath: "Old.swift",
      status: .renamed, isStaged: true, isUnstaged: false, isBinary: false
    )
    #expect(WorktreeDiffFileActions.commands(.discard, file: renamed) == nil)
    #expect(WorktreeDiffFileActions.commands(.unstage, file: renamed)?.first == [
      "restore", "--staged", "--", "Old.swift", "New.swift",
    ])
    let unsafe = WorktreeDiffFile(
      path: "../escape", displayPath: "../escape", originalPath: nil, displayOriginalPath: nil,
      status: .untracked, isStaged: false, isUnstaged: false, isBinary: false
    )
    #expect(WorktreeDiffFileActions.commands(.discard, file: unsafe) == nil)
  }

  @Test func inlineCommentsPinToTheirSideAndResolveWithoutLeavingTheTray() throws {
    let tray = InspectorDiffCommentTray()
    let lines = Self.sampleLines
    let removed = try #require(lines.first { $0.text == "old a" })
    let added = try #require(lines.first { $0.text == "new a" })
    let oldTarget = try #require(removed.commentTarget(for: "a.swift"))
    let newTarget = try #require(added.commentTarget(for: "a.swift"))
    #expect(oldTarget.side == .old)
    #expect(newTarget.side == .new)

    let onOld = InspectorDiffComment(path: "a.swift", startLine: oldTarget.line, body: "old note", side: .old)
    let onNew = InspectorDiffComment(path: "a.swift", startLine: newTarget.line, body: "new note", side: .new)
    tray.add(onOld)
    tray.add(onNew)
    #expect(tray.pinned(path: "a.swift", side: .old, line: 2).map(\.body) == ["old note"])
    #expect(tray.pinned(path: "a.swift", side: .new, line: 2).map(\.body) == ["new note"])

    let pins = DiffRowContext.pins(for: "a.swift", in: tray.comments)
    #expect(pins[DiffPinKey(side: .old, line: 2)]?.count == 1)
    #expect(pins[DiffPinKey(side: .new, line: 2)]?.count == 1)

    tray.setResolved(id: onOld.id, true)
    #expect(tray.count == 2)
    #expect(tray.openCount == 1)
    #expect(!tray.formattedNotes().contains("old note"), "resolved notes are not sent to an agent")
    #expect(tray.formattedNotes().contains("new note"))
    tray.remove(id: onNew.id)
    #expect(tray.comments.map(\.body) == ["old note"])
  }

  /// `@@` hunk, context, two removed, one added, `@@` hunk, one added.
  private static let sampleLines: [WorktreeDiffLine] = [
    WorktreeDiffLine(id: 0, kind: .hunk, text: "@@ -1,3 +1,2 @@", oldLine: nil, newLine: nil),
    WorktreeDiffLine(id: 1, kind: .context, text: "same", oldLine: 1, newLine: 1),
    WorktreeDiffLine(id: 2, kind: .removed, text: "old a", oldLine: 2, newLine: nil),
    WorktreeDiffLine(id: 3, kind: .removed, text: "old b", oldLine: 3, newLine: nil),
    WorktreeDiffLine(id: 4, kind: .added, text: "new a", oldLine: nil, newLine: 2),
    WorktreeDiffLine(id: 5, kind: .hunk, text: "@@ -9 +8,2 @@", oldLine: nil, newLine: nil),
    WorktreeDiffLine(id: 6, kind: .added, text: "only new", oldLine: nil, newLine: 9),
  ]
}
