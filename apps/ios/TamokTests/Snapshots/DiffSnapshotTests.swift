import Foundation
import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

/// The diff viewer (TAM-23) in light and dark at the default, xxLarge and accessibility3 Dynamic Type sizes
/// (TAM-54): tinted added and removed lines with their edge, the gutter, highlighting, a hunk header, a meta line
/// and a long line that wraps instead of hiding off the side.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct DiffSnapshotTests {
  static let path = "Sources/Config/Parser.swift"

  static let diff = FileDiff(
    sessionId: "s1",
    path: path,
    lines: [
      DiffLine(kind: .meta, text: "diff --git a/Sources/Config/Parser.swift b/Sources/Config/Parser.swift"),
      DiffLine(kind: .hunk, text: "@@ -96,7 +96,9 @@ struct Parser {"),
      DiffLine(kind: .context, text: "  let source: String", oldLine: 96, newLine: 96),
      DiffLine(kind: .removed, text: "  var index = 0", oldLine: 97),
      DiffLine(kind: .added, text: "  // The lexer owns the position now.", newLine: 97),
      DiffLine(kind: .added, text: "  var lexer: Lexer", newLine: 98),
      DiffLine(kind: .context, text: "", oldLine: 98, newLine: 99),
      DiffLine(
        kind: .added,
        text: "  func parse() throws -> Config { try Config(tokens: lexer.tokens(limit: 4096, keepComments: false)) }",
        newLine: 100
      ),
      DiffLine(kind: .removed, text: "  func parse() -> Config? { nil }", oldLine: 99),
      DiffLine(kind: .context, text: "}", oldLine: 100, newLine: 101),
      DiffLine(kind: .meta, text: "\\ No newline at end of file"),
    ]
  )

  static let file = ChangedFile(path: path, status: .modified, additions: 4, deletions: 2)

  @Test(arguments: TamokSnapshot.Appearance.allCases, TamokSnapshot.typeSizes)
  func diffViewer(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    TamokSnapshot.assert(
      FileDiffContent(path: Self.path, file: Self.file, diff: Self.diff),
      named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: 640
    )
  }
}
