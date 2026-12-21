import AppKit
import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorktreeSidebarTests {
  private func tree(_ name: String, _ branch: String?, main: Bool = false) -> WorktreeEntry {
    WorktreeEntry(path: "/repos/" + name, branch: branch, isMain: main)
  }

  @Test func defaultFirstThenSharedPrefixesInterleavedAlphabetically() {
    let groups = WorktreeGrouping.groups([
      tree("app", "lead/merge", main: true),
      tree("app-fix-b", "fix/zeta"),
      tree("app-chore", "chore/public-prep"),
      tree("app-feat-b", "feat/live-draft"),
      tree("app-feat-a", "feat/Persistent-navigation"),
      tree("app-fix-a", "fix/alpha"),
      tree("app-integration", "integration"),
      tree("detached", nil),
    ])
    #expect(groups.map(\.prefix) == [nil, "feat", "fix", nil])
    #expect(Set(groups.map(\.id)).count == groups.count)
    #expect(groups[0].rows.map(\.title) == ["lead/merge", "chore/public-prep", "detached"])
    #expect(groups[0].rows.map(\.isDefault) == [true, false, false])
    #expect(groups[1].rows.map(\.title) == ["live-draft", "Persistent-navigation"])
    #expect(groups[1].rows.map(\.branch) == ["feat/live-draft", "feat/Persistent-navigation"])
    #expect(groups[2].rows.map(\.title) == ["alpha", "zeta"])
    #expect(groups[3].rows.map(\.title) == ["integration"])
  }

  @Test func theDefaultCheckoutNeverJoinsAPrefixGroup() {
    let groups = WorktreeGrouping.groups([
      tree("main", "feat/root", main: true), tree("a", "feat/a"), tree("b", "feat/b"),
    ])
    #expect(groups.map(\.prefix) == [nil, "feat"])
    #expect(groups[0].rows.map(\.title) == ["feat/root"])
    #expect(groups[1].rows.map(\.title) == ["a", "b"])
  }

  @Test func prefixNeedsTextOnBothSidesOfTheSlash() {
    #expect(WorktreeGrouping.prefix(of: "feat/x") == "feat")
    #expect(WorktreeGrouping.prefix(of: "feat/x/y") == "feat")
    #expect(WorktreeGrouping.prefix(of: "/x") == nil)
    #expect(WorktreeGrouping.prefix(of: "feat/") == nil)
    #expect(WorktreeGrouping.prefix(of: "main") == nil)
    #expect(WorktreeGrouping.prefix(of: nil) == nil)
  }

  @Test func folderLineAppearsOnlyWhenItAddsInformation() {
    let rows = WorktreeGrouping.groups([
      tree("tamok", "main", main: true),
      tree("feat-a", "feat/a"),
      tree("custom-checkout", "feat/b"),
      tree("main", "main"),
    ]).flatMap(\.rows)
    let byPath = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0) })
    #expect(byPath["/repos/tamok"]?.showsFolderName == true)
    #expect(byPath["/repos/feat-a"]?.showsFolderName == false)
    #expect(byPath["/repos/custom-checkout"]?.showsFolderName == true)
    #expect(byPath["/repos/main"]?.showsFolderName == false)
  }

  @Test func numstatCountsTextLinesAndSkipsBinaryAndMalformedLines() {
    let output = "10\t2\tSources/A.swift\n-\t-\tlogo.png\n3\t0\tdocs/b c.md\ngarbage\n\n7\tx\tc\n"
    #expect(LineChanges.parse(numstat: Data(output.utf8)) == LineChanges(added: 20, removed: 2))
    #expect(LineChanges.parse(numstat: Data()) == LineChanges())
    let huge = "\(Int.max)\t1\ta\n5\t1\tb\n"
    #expect(LineChanges.parse(numstat: Data(huge.utf8)) == LineChanges(added: Int.max, removed: 2))
  }

  @Test func changeCountsComeFromTheCheckoutsOwnWorkingTree() async throws {
    let root = URL(filePath: "/private/tmp/changes-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    // The main checkout replaced one committed line; the sibling has only an untracked file.
    #expect(await LineChanges.read(path: fixture.main.path) == LineChanges(added: 1, removed: 1))
    #expect(await LineChanges.read(path: fixture.sibling.path) == LineChanges())
    // A diff driver configured by the checkout must never run.
    try fixture.write("*.swift diff=probe\n", at: fixture.main.appending(path: ".gitattributes"))
    try fixture.git(["config", "diff.probe.command", "touch " + root.appending(path: "driver-ran").path])
    try fixture.git(["config", "diff.probe.textconv", "touch " + root.appending(path: "textconv-ran").path])
    try fixture.write("let a = 1\n", at: fixture.main.appending(path: "A.swift"))
    try fixture.git(["add", "A.swift", ".gitattributes"])
    try fixture.git(["commit", "-m", "Swift file"])
    try fixture.write("let a = 2\nlet b = 3\n", at: fixture.main.appending(path: "A.swift"))
    #expect(await LineChanges.read(path: fixture.main.path) == LineChanges(added: 3, removed: 2))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "driver-ran").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "textconv-ran").path))
    #expect(await LineChanges.read(path: root.appending(path: "missing").path) == nil)
  }

  @Test func rowLabelReadsEveryVisibleFactInOrder() {
    let row = WorktreeRow(path: "/repos/app-feat-a", branch: "feat/a", isDefault: false, title: "a")
    let badge = PullRequestBadge(number: 38, state: .open, checks: .failing)
    let status = WorktreeRowStatus(
      changes: LineChanges(added: 12, removed: 3), pullRequest: badge, agents: [.claude]
    )
    #expect(status.accessibilityLabel(for: row) ==
      "Checkout, feat/a, folder app-feat-a, Claude running, 12 lines added, 3 removed, "
      + "pull request 38, open, checks failing")
    let main = WorktreeRow(path: "/repos/app", branch: "main", isDefault: true, title: "main")
    #expect(WorktreeRowStatus().accessibilityLabel(for: main) == "Checkout, main, folder app, Default")
  }

  @Test func agentMarksUseTheBundledPhoneArtwork() {
    for mark in [AgentIdentity.Mark.claude, .codex, .opencode, .gemini, .pi, .kimi] {
      #expect(SidebarAgentMark.image(mark) != nil, "\(mark)")
    }
    #expect(SidebarAgentMark.image(.shell) == nil)
    #expect(LocalShell(id: UUID(), folder: "/x", agent: .codex).mark == .codex)
    #expect(LocalShell(id: UUID(), folder: "/x", agent: .pi).mark == .pi)
    #expect(LocalShell(id: UUID(), folder: "/x").mark == nil)
  }
}
