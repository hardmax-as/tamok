import CoreGraphics
import TamokClient
import TamokProtocol

/// Pure tree grouping helper for the macOS session sidebar (TAM-246).
enum SessionTreeGrouping {
  static let indentPerLevel: CGFloat = 14

  /// Orders `sessions` so worker children appear immediately below their live parent in the same section.
  static func order(_ sessions: [SessionSummary], maxDepth: Int = 1) -> [SessionHierarchy.Entry] {
    SessionHierarchy.order(sessions, maxDepth: maxDepth)
  }

  /// Leading indentation in points for `depth` (`0` for top-level / unlinked / orphaned rows).
  static func leadingIndent(for depth: Int) -> CGFloat {
    guard depth > 0 else { return 0 }
    return CGFloat(min(depth, 2)) * indentPerLevel
  }
}
