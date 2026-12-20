import Foundation
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LocalSidebarTests {
  @Test func folderAndWorktreeGlyphsLeaveRepositoryHeadingsUnadorned() {
    #expect(LocalSidebarLabel.Kind.folder.symbol == "folder")
    #expect(LocalSidebarLabel.Kind.repository.symbol == nil)
    #expect(LocalSidebarLabel.Kind.worktree.symbol == "arrow.triangle.branch")
  }

  @Test func localCatalogKeepsLiteralNamesAndGitCheckoutIdentity() async throws {
    let root = URL(filePath: "/private/tmp/sidebar-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    try fixture.git(["branch", "-m", "trunk"])
    let folderName = "Literal %2F + [notes].git"
    let folder = root.appending(component: folderName)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

    let local = await LocalRepositories.read(
      development: root.appending(path: "development"),
      added: [folder.path],
      selection: fixture.main.path
    )
    let plain = try #require(local.first { $0.id == folder.path })
    let repo = try #require(local.first { $0.id == fixture.main.path })
    #expect(plain.kind == .folder && plain.name == folderName)
    #expect(repo.kind == .git && repo.name == fixture.main.lastPathComponent)
    #expect(repo.worktrees?.first?.isMain == true && repo.worktrees?.first?.branch == "trunk")
  }
}
