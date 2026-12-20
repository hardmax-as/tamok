import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

extension RepositoryAttachmentTests {
  @Test(arguments: [false, true])
  func aLinkedCheckoutBindsTheResolvedGitDirectory(rewriteMarker: Bool) async throws {
    let repo = try await ThrowawayRepo.make(withOrigin: false)
    defer { repo.delete() }
    let resolved = try #require(realpath(repo.base.path, nil))
    defer { free(resolved) }
    let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    let linked = base.appending(path: "linked")
    let other = base.appending(path: "other")
    try await repo.git(["worktree", "add", "--detach", linked.path])
    try await repo.git(["worktree", "add", "--detach", other.path])
    let marker = linked.appending(path: ".git")
    // Git accepts relative gitfile entries. Editing through the handle preserves the marker inode.
    let handle = try FileHandle(forWritingTo: marker)
    defer { try? handle.close() }
    func point(at name: String) throws {
      try handle.truncate(atOffset: 0)
      try handle.seek(toOffset: 0)
      try handle.write(contentsOf: Data("gitdir: ../repo/.git/worktrees/\(name)\n".utf8))
    }
    try point(at: "linked")
    let world = try await world(folder: linked, repository: false)
    #expect(SessionRegistry.repositoryAttachmentTarget(for: world.session) == world.choice)
    _ = try await world.save("before.png")
    if rewriteMarker {
      try point(at: "other")
    } else {
      let entries = base.appending(path: "repo/.git/worktrees")
      try FileManager.default.moveItem(at: entries.appending(path: "linked"), to: entries.appending(path: "old"))
      try FileManager.default.moveItem(at: entries.appending(path: "other"), to: entries.appending(path: "linked"))
    }
    let changed = try #require(SessionRegistry.repositoryAttachmentTarget(for: world.session))
    #expect(changed.identity != world.choice.identity)
    await #expect(throws: WireError.self) { try await world.save("attachments/after.png") }
    #expect(!FileManager.default.fileExists(atPath: linked.appending(path: "attachments").path))
  }
}
