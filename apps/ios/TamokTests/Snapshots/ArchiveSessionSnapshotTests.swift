import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

/// The archive sheet for a finished session, in light and dark and at a large text size: it names the session,
/// machine, folder and branch, says what Archive does, and that the terminal is closed on the Mac.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct ArchiveSessionSnapshotTests {
  static let target = ArchiveTarget(
    hostId: "mac", hostName: "Studio Mac", session: SessionSummary(
      id: "tmux:default:%2", title: "Write release notes", agent: "shell", source: "tmux",
      cwd: "/Users/demo/dev/docs", state: .idle, statusSource: .heuristic, updatedAt: Date(timeIntervalSince1970: 0),
      branch: "docs/release-1.4", capabilities: [.readScreen, .park]
    )
  )

  @Test func archive() {
    let sheet = ArchiveSessionSheet(target: Self.target, archive: { nil })
    TamokSnapshot.assert(sheet, named: "light", appearance: .light, height: 640)
    TamokSnapshot.assert(sheet, named: "dark", appearance: .dark, height: 640)
    TamokSnapshot.assert(sheet, named: "accessibility3", appearance: .light, size: .accessibility3, height: 2200)
  }
}
