import Foundation
@testable import TamokHost
import Testing

/// The file preview policy (TAM-25): one test per allow and deny rule, on a throwaway tree with its own home,
/// worktree, attachments folder and temporary folder. Never the real home.
@Suite(.timeLimit(.minutes(5)))
struct FileAccessPolicyTests {
  struct Tree {
    let base: URL
    var home: String {
      base.appendingPathComponent("home").path
    }

    var worktree: String {
      home + "/dev/shop"
    }

    var attachments: String {
      base.appendingPathComponent("data/attachments/fixture_auth-0000").path
    }

    var temporary: String {
      base.appendingPathComponent("tmpzone").path
    }

    var policy: FileAccessPolicy {
      FileAccessPolicy(home: home, temporaryRoots: [temporary])
    }

    func resolve(_ path: String, mentioned: Set<String> = []) throws(FileAccessPolicy.Denial) -> String {
      try policy.resolve(path, worktree: worktree, attachments: attachments) { mentioned.contains($0) }
    }

    func write(_ path: String, _ text: String = "x") throws {
      let url = URL(fileURLWithPath: path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: url)
    }

    func link(_ path: String, to target: String) throws {
      try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
    }
  }

  static func tree() throws -> Tree {
    let tree = try Tree(base: makeTempDirectory())
    let shop = tree.worktree
    for path in [
      "\(shop)/README.md", "\(shop)/docs/screens/login.png", "\(shop)/.env", "\(shop)/.env.local",
      "\(shop)/config/.npmrc", "\(shop)/.git/config", "\(shop)/keys/server.pem", "\(shop)/keys/AuthKey_ABC.p8",
      "\(shop)/keys/dev.key", "\(shop)/keys/cert.p12", "\(shop)/id_rsa", "\(shop)/deploy/id_ed25519.pub",
      "\(shop)/config/credentials.json", "\(shop)/config/client_secret.txt", "\(shop)/Library/Keychains/x.txt",
      "\(shop)/login.keychain-db", "\(tree.home)/.ssh/id_ed25519", "\(tree.home)/.aws/credentials",
      "\(tree.home)/notes.txt", "\(tree.home)/Library/Keychains/login.keychain-db",
      "\(tree.attachments)/20261128-101500-IMG_0042.jpg", "\(tree.temporary)/shot.png",
      "\(tree.temporary)/other.png", "\(tree.base.path)/outside.txt",
    ] {
      try tree.write(path)
    }
    try tree.link("\(shop)/link-in", to: "\(shop)/README.md")
    try tree.link("\(shop)/link-out", to: "\(tree.home)/notes.txt")
    try tree.link("\(shop)/link-ssh", to: "\(tree.home)/.ssh/id_ed25519")
    try tree.link("\(shop)/link-env", to: "\(shop)/.env")
    try tree.link("\(shop)/docs/link-dir", to: tree.home)
    return tree
  }

  private func expectDenied(
    _ denial: FileAccessPolicy.Denial,
    _ tree: Tree,
    _ path: String,
    mentioned: Set<String> = [],
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(throws: denial, sourceLocation: sourceLocation) { try tree.resolve(path, mentioned: mentioned) }
  }

  // MARK: Allowed

  @Test func filesInTheWorktreeAbsoluteAndRelative() throws {
    let tree = try Self.tree()
    let real = try tree.resolve(tree.worktree + "/docs/screens/login.png")
    #expect(real.hasSuffix("/home/dev/shop/docs/screens/login.png"))
    #expect(try tree.resolve("docs/screens/login.png") == real)
    #expect(try tree.resolve("./docs/../docs/screens/login.png") == real)
    #expect(try tree.resolve("~/dev/shop/README.md").hasSuffix("/shop/README.md"))
  }

  @Test func filesInTheSessionsAttachmentsFolder() throws {
    let tree = try Self.tree()
    #expect(try tree.resolve(tree.attachments + "/20261128-101500-IMG_0042.jpg").hasSuffix("IMG_0042.jpg"))
  }

  @Test func aSymlinkThatStaysInsideTheWorktree() throws {
    let tree = try Self.tree()
    #expect(try tree.resolve("link-in").hasSuffix("/shop/README.md"))
  }

  @Test func aTemporaryFileOnlyWhenTheSessionNamedIt() throws {
    let tree = try Self.tree()
    let shot = tree.temporary + "/shot.png"
    #expect(try tree.resolve(shot, mentioned: [shot]).hasSuffix("/tmpzone/shot.png"))
    expectDenied(.outsideRoots, tree, tree.temporary + "/other.png", mentioned: [shot])
  }

  // MARK: Denied: dotfiles, keys, credentials, keychains

  @Test func dotfilesAndEnvFiles() throws {
    let tree = try Self.tree()
    for path in [".env", ".env.local", "config/.npmrc", ".git/config", tree.worktree + "/.env"] {
      expectDenied(.sensitive, tree, path)
    }
  }

  @Test func sshAndAwsFolders() throws {
    let tree = try Self.tree()
    expectDenied(.sensitive, tree, "~/.ssh/id_ed25519")
    expectDenied(.sensitive, tree, tree.home + "/.aws/credentials")
  }

  @Test func keysAndCertificates() throws {
    let tree = try Self.tree()
    for path in ["keys/server.pem", "keys/AuthKey_ABC.p8", "keys/dev.key", "keys/cert.p12", "id_rsa"] {
      expectDenied(.sensitive, tree, path)
    }
    expectDenied(.sensitive, tree, "deploy/id_ed25519.pub")
  }

  @Test func credentialAndSecretFiles() throws {
    let tree = try Self.tree()
    expectDenied(.sensitive, tree, "config/credentials.json")
    expectDenied(.sensitive, tree, "config/client_secret.txt")
  }

  @Test func keychainFiles() throws {
    let tree = try Self.tree()
    expectDenied(.sensitive, tree, "login.keychain-db")
    expectDenied(.sensitive, tree, "Library/Keychains/x.txt")
    expectDenied(.sensitive, tree, "~/Library/Keychains/login.keychain-db")
  }

  // MARK: Denied: outside the roots

  @Test func symlinksThatLeaveTheRootsOrReachASensitiveFile() throws {
    let tree = try Self.tree()
    expectDenied(.outsideRoots, tree, "link-out")
    expectDenied(.sensitive, tree, "link-ssh")
    expectDenied(.sensitive, tree, "link-env")
    expectDenied(.outsideRoots, tree, "docs/link-dir/notes.txt")
  }

  @Test func traversalAndFilesOutsideEveryRoot() throws {
    let tree = try Self.tree()
    expectDenied(.outsideRoots, tree, "../../../outside.txt")
    expectDenied(.outsideRoots, tree, tree.base.path + "/outside.txt")
    expectDenied(.outsideRoots, tree, "~/notes.txt")
    expectDenied(.outsideRoots, tree, "/etc/hosts")
  }

  @Test func theHomeFolderOrSlashIsNeverARoot() throws {
    let tree = try Self.tree()
    #expect(tree.policy.acceptableRoot(tree.home) == nil)
    #expect(tree.policy.acceptableRoot("/") == nil)
    #expect(tree.policy.acceptableRoot(tree.base.path) == nil, "a folder that holds the home folder")
    #expect(tree.policy.acceptableRoot(tree.worktree) != nil)
    #expect(throws: FileAccessPolicy.Denial.outsideRoots) {
      try tree.policy.resolve("notes.txt", worktree: tree.home, attachments: nil) { _ in false }
    }
  }

  // MARK: Denied: not a file, bad input

  @Test func foldersMissingFilesAndBadPaths() throws {
    let tree = try Self.tree()
    expectDenied(.notAFile, tree, "docs")
    expectDenied(.notFound, tree, "docs/missing.png")
    expectDenied(.invalidPath, tree, "")
    expectDenied(.invalidPath, tree, "docs/a\u{0}b.png")
    expectDenied(.invalidPath, tree, "docs/a\nb.png")
    expectDenied(.invalidPath, tree, "~root/x")
    expectDenied(.invalidPath, tree, String(repeating: "a/", count: 600))
    #expect(throws: FileAccessPolicy.Denial.invalidPath) {
      try tree.policy.resolve("README.md", worktree: nil, attachments: nil) { _ in false }
    }
  }
}
