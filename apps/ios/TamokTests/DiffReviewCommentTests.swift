import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Inline diff review comments staged into the session composer draft (TAM-247).
@Suite(.timeLimit(.minutes(5)))
struct DiffReviewCommentTests {
  @Test func formatsSingleLineAndRangeMarkdown() {
    let single = DiffReviewComment(path: "Sources/App.swift", startLine: 42, body: "Check nil branch")
    #expect(single.locationLabel == "Sources/App.swift:42")
    #expect(single.formattedMarkdown == "- `Sources/App.swift:42` — Check nil branch")

    let range = DiffReviewComment(
      path: "Sources/App.swift", startLine: 42, endLine: 48, body: "Extract helper\nKeep error handling"
    )
    #expect(range.locationLabel == "Sources/App.swift:42-48")
    #expect(range.formattedMarkdown == "- `Sources/App.swift:42-48` — Extract helper\n  Keep error handling")
  }

  @Test func sanitizesControlCharactersAndCapsBodyLength() {
    let malicious = DiffReviewComment(
      path: "Sources/\u{1B}[31mEvil\u{00}\nFile.swift",
      startLine: 0,
      endLine: -5,
      snippet: "let x = 1\u{07}",
      body: "Fix \u{1B}[2Jthis " + String(repeating: "a", count: DiffReviewComment.maxBodyCharacters + 200)
    )
    #expect(malicious.startLine == 1)
    #expect(malicious.endLine == 1)
    #expect(!malicious.path.contains("\u{1B}"))
    #expect(!malicious.path.contains("\u{00}"))
    #expect(!malicious.path.contains("\n"))
    #expect(!malicious.body.contains("\u{1B}"))
    #expect(malicious.body.count == DiffReviewComment.maxBodyCharacters)
    #expect(malicious.snippet == "let x = 1")
  }

  @Test func appendsWithoutOverwritingExistingDraft() {
    let first = DiffReviewComment(path: "a.swift", startLine: 10, body: "Rename variable")
    let second = DiffReviewComment(path: "b.swift", startLine: 20, endLine: 24, body: "Add guard")

    let fromEmpty = DiffReviewComment.append(first, to: "")
    #expect(fromEmpty == "- `a.swift:10` — Rename variable")

    let stacked = DiffReviewComment.append(second, to: fromEmpty)
    #expect(stacked == "- `a.swift:10` — Rename variable\n- `b.swift:20-24` — Add guard")

    let withExistingProse = DiffReviewComment.append(first, to: "Please review these:")
    #expect(withExistingProse == "Please review these:\n- `a.swift:10` — Rename variable")

    let withTrailingNewline = DiffReviewComment.append(first, to: "Existing line\n")
    #expect(withTrailingNewline == "Existing line\n- `a.swift:10` — Rename variable")

    let blankComment = DiffReviewComment(path: "a.swift", startLine: 10, body: "   \n  ")
    #expect(blankComment.isEmpty)
    #expect(DiffReviewComment.append(blankComment, to: "Keep me") == "Keep me")
  }

  @Test func stagingCommentUpdatesDraftAndPersistsWithoutSending() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let key = HostSessionKey(hostId: "mac-one", sessionId: "s1")
    let disk = ComposerDraftStore(root: root, key: key)
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
    model.draft = "Existing note"

    let comment = DiffReviewComment(path: "apps/ios/Tamok/Session/FileDiffView.swift", startLine: 88, body: "Wrap line")
    let staged = model.stageDiffComment(comment)
    #expect(staged)
    #expect(model.draft == "Existing note\n- `apps/ios/Tamok/Session/FileDiffView.swift:88` — Wrap line")
    #expect(client.calls.isEmpty, "Staging a diff comment must never send or type into the session")

    let (reopened, _) = SessionDetailModelTests().make(
      permission: nil,
      draftStore: ComposerDraftStore(root: root, key: key)
    )
    #expect(reopened.draft == model.draft)
  }

  @Test func readOnlySessionRefusesStagingComment() {
    let (model, client) = SessionDetailModelTests().make(capabilities: [.readTranscript], permission: nil)
    model.draft = "Unchanged"
    let comment = DiffReviewComment(path: "file.swift", startLine: 5, body: "Note")
    #expect(!model.stageDiffComment(comment))
    #expect(model.draft == "Unchanged")
    #expect(client.calls.isEmpty)
  }

  @Test func diffLineTargetAcceptsCodeLinesAndRejectsHeaders() {
    let hunk = DiffLine(kind: .hunk, text: "@@ -1,3 +1,4 @@", oldLine: nil, newLine: nil)
    #expect(DiffLineTarget(path: "a.swift", line: hunk) == nil)

    let added = DiffLine(kind: .added, text: "let count = 1", oldLine: nil, newLine: 14)
    let target = DiffLineTarget(path: "a.swift", line: added, maxLine: 30)
    #expect(target?.startLine == 14)
    #expect(target?.maxLine == 30)
    #expect(target?.snippet == "let count = 1")

    let removed = DiffLine(kind: .removed, text: "let old = 0", oldLine: 9, newLine: nil)
    let removedTarget = DiffLineTarget(path: "a.swift", line: removed)
    #expect(removedTarget?.startLine == 9)
    #expect(removedTarget?.maxLine == 9)
  }
}
