import Foundation
import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

/// Tool groups in the chat (TAM-155): a collapsed group, and an expanded one whose header and content parts draw one
/// card with a single hairline, in light and dark at the default and accessibility3 sizes.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct ToolGroupSnapshotTests {
  nonisolated static let sizes: [DynamicTypeSize] = [.large, .accessibility3]

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func collapsedAndExpanded(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    TamokSnapshot.assert(
      Self.scene,
      named: "groups-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size == .accessibility3 ? 760 : 460
    )
  }

  static var scene: some View {
    LazyVStack(alignment: .leading, spacing: ToolGroupView.rowSpacing, pinnedViews: .sectionHeaders) {
      ToolGroupView(row: row(id: "a"), previews: nil, open: { _ in })
      ToolGroupView(row: row(id: "b"), previews: nil, open: { _ in }, expanded: true)
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
  }

  static func row(id: String) -> ConversationRow {
    let start = Date(timeIntervalSince1970: 0)
    let edit = TranscriptEntry(
      id: "\(id)1", role: .tool, text: "Sources/Config/Parser.swift: allow a trailing comma", toolName: "Edit",
      timestamp: start
    )
    var test = TranscriptEntry(
      id: "\(id)2", role: .tool, text: "swift test", toolName: "Bash", timestamp: start.addingTimeInterval(12)
    )
    test.toolResult = ToolResult(
      failed: true,
      endedAt: start.addingTimeInterval(18),
      output: "Executed 41 tests, with 3 failures (0 unexpected) in 0.214 seconds"
    )
    return ConversationRow(id: "\(id)1", entries: [edit, test])
  }
}
