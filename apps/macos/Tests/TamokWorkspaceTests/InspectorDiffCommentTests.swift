import Foundation
@testable import TamokWorkspace
import Testing

/// Mac Workspace inspector inline review comment tray and terminal insertion safety (TAM-247).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct InspectorDiffCommentTests {
  @Test func stagesFormatsRemovesAndClearsComments() {
    let tray = InspectorDiffCommentTray()
    #expect(tray.isEmpty)
    #expect(tray.comments.isEmpty)

    let first = InspectorDiffComment(path: "Sources/File.swift", startLine: 18, body: "Guard empty input")
    let second = InspectorDiffComment(path: "Sources/File.swift", startLine: 25, endLine: 30, body: "Split helper")
    let fileLevel = InspectorDiffComment(path: "README.md", body: "Clarify setup")
    let blank = InspectorDiffComment(path: "Sources/File.swift", startLine: 1, body: "   \n ")

    #expect(tray.add(first))
    #expect(tray.add(second))
    #expect(tray.add(fileLevel))
    #expect(!tray.add(blank))
    #expect(tray.count == 3)

    #expect(tray.formattedNotes() == """
    - `Sources/File.swift:18` — Guard empty input
    - `Sources/File.swift:25-30` — Split helper
    - `README.md` — Clarify setup
    """)

    tray.remove(id: second.id)
    #expect(tray.count == 2)
    #expect(!tray.formattedNotes().contains("25-30"))

    tray.clear()
    #expect(tray.isEmpty)
    #expect(tray.formattedNotes().isEmpty)
  }

  @Test func sanitizesUntrustedControlSequencesAndCapsLength() {
    let comment = InspectorDiffComment(
      path: "Sources/\u{1B}[31mBad\u{00}\nPath.swift",
      startLine: 4,
      body: "Fix \u{1B}[2Jthis " + String(repeating: "x", count: InspectorDiffComment.maxBodyCharacters + 100)
    )
    #expect(!comment.path.contains("\u{1B}"))
    #expect(!comment.path.contains("\u{00}"))
    #expect(!comment.path.contains("\n"))
    #expect(!comment.body.contains("\u{1B}"))
    #expect(comment.body.count == InspectorDiffComment.maxBodyCharacters)
  }

  @Test func terminalInsertionNeverEmitsTrailingEnterOrUnbracketedNewlines() {
    let tray = InspectorDiffCommentTray()
    tray.add(InspectorDiffComment(path: "a.swift", startLine: 10, body: "First note\n"))
    tray.add(InspectorDiffComment(path: "b.swift", startLine: 20, body: "Second note\r\n"))

    let plain = tray.terminalInsertionPayload(bracketedPaste: false)
    #expect(!plain.isEmpty)
    #expect(!plain.contains("\n"), "Unbracketed terminal insertion must never emit newlines")
    #expect(!plain.contains("\r"), "Unbracketed terminal insertion must never emit carriage returns")
    #expect(plain.contains("a.swift:10"))
    #expect(plain.contains("b.swift:20"))

    let bracketed = tray.terminalInsertionPayload(bracketedPaste: true)
    #expect(bracketed.hasPrefix("\u{1B}[200~"))
    #expect(bracketed.hasSuffix("\u{1B}[201~"))
    #expect(!bracketed.hasSuffix("\n"))
    #expect(!bracketed.hasSuffix("\r"))
    #expect(bracketed.contains("a.swift:10"))
    #expect(bracketed.contains("b.swift:20"))
  }

  @Test func reviewTrayIsScopedPerWorkspaceInspectorInstance() {
    let firstInspector = WorkspaceInspector()
    let secondInspector = WorkspaceInspector()
    firstInspector.reviewTray.add(InspectorDiffComment(path: "a.swift", startLine: 1, body: "Note"))
    #expect(firstInspector.reviewTray.count == 1)
    #expect(secondInspector.reviewTray.isEmpty)
  }
}
