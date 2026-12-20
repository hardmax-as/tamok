import Darwin
import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalWorktreeCopyTests {
  private struct CopyTestSetup {
    let root = URL(filePath: "/private/tmp/tamok-wtcopy-" + String(UUID().uuidString.prefix(8)))
    let domain = "tamok.test.wtcopy." + UUID().uuidString
    let defaults: UserDefaults
    let fixture: WorktreeFixture

    init() throws {
      defaults = try #require(UserDefaults(suiteName: domain))
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      fixture = try WorktreeFixture(root: root)
    }

    func workspace() -> Workspace {
      let local = LocalWorkspace(
        defaults: defaults,
        home: root,
        environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path]
      )
      return Workspace(defaults: defaults, local: local)
    }

    func remove() {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
  }

  @Test func copiesIgnoredAndUntrackedFilesWithSafetyGuards() async throws {
    let setup = try CopyTestSetup()
    defer { setup.remove() }
    let main = setup.fixture.main
    let fm = FileManager.default

    // Configure .gitignore and create ignored files, heavy caches, untracked files, and an escaping symlink.
    try setup.fixture.write(
      ".env\nconfig/local.json\n.build/\nnode_modules/\nDerivedData/\nescape.env\n",
      at: main.appending(path: ".gitignore")
    )
    try setup.fixture.git(["add", ".gitignore"])
    try setup.fixture.git(["commit", "-m", "Add gitignore"])

    try setup.fixture.write("SECRET=1\n", at: main.appending(path: ".env"))
    try fm.createDirectory(at: main.appending(path: "config"), withIntermediateDirectories: true)
    try setup.fixture.write(#"{"port":3000}"#, at: main.appending(path: "config/local.json"))

    // Heavy ignored build caches that MUST be skipped.
    try fm.createDirectory(at: main.appending(path: ".build/debug"), withIntermediateDirectories: true)
    try setup.fixture.write("binary", at: main.appending(path: ".build/debug/app"))
    try fm.createDirectory(at: main.appending(path: "node_modules/pkg"), withIntermediateDirectories: true)
    try setup.fixture.write("module", at: main.appending(path: "node_modules/pkg/index.js"))
    try fm.createDirectory(at: main.appending(path: "DerivedData/build"), withIntermediateDirectories: true)
    try setup.fixture.write("cache", at: main.appending(path: "DerivedData/build/out"))

    // Symlink escaping the repository root MUST be rejected.
    let outsideSecret = setup.root.appending(path: "outside-secret.txt")
    try setup.fixture.write("top-secret", at: outsideSecret)
    try fm.createSymbolicLink(
      atPath: main.appending(path: "escape.env").path,
      withDestinationPath: "../../outside-secret.txt"
    )

    // Untracked file (not ignored).
    try setup.fixture.write("todo item\n", at: main.appending(path: "scratch.txt"))

    // Create a clean destination directory with a pre-existing file that MUST NOT be overwritten.
    let destination = setup.root.appending(path: "dest-worktree")
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    try setup.fixture.write("KEEP-EXISTING\n", at: destination.appending(path: "scratch.txt"))

    let report = await LocalWorktreeFileCopy.copy(
      from: main.path,
      to: destination.path,
      options: WorktreeFileCopyOptions(copyIgnored: true, copyUntracked: true)
    )

    #expect(try String(contentsOf: destination.appending(path: ".env"), encoding: .utf8) == "SECRET=1\n")
    #expect(try String(contentsOf: destination.appending(path: "config/local.json"), encoding: .utf8)
      == #"{"port":3000}"#)
    #expect(!fm.fileExists(atPath: destination.appending(path: ".build/debug/app").path))
    #expect(!fm.fileExists(atPath: destination.appending(path: "node_modules/pkg/index.js").path))
    #expect(!fm.fileExists(atPath: destination.appending(path: "DerivedData/build/out").path))
    #expect(!fm.fileExists(atPath: destination.appending(path: "escape.env").path))
    #expect(try String(contentsOf: destination.appending(path: "scratch.txt"), encoding: .utf8) == "KEEP-EXISTING\n")
    #expect(report.warnings.contains { $0.contains("escape.env") })
  }

  @Test func enforcesFileSizeAndFileCountCaps() async throws {
    let setup = try CopyTestSetup()
    defer { setup.remove() }
    let main = setup.fixture.main
    let fm = FileManager.default

    try setup.fixture.write("a", at: main.appending(path: "u1.txt"))
    try setup.fixture.write("b", at: main.appending(path: "u2.txt"))
    try setup.fixture.write(String(repeating: "x", count: 200), at: main.appending(path: "big.txt"))

    let destination = setup.root.appending(path: "dest-capped")
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)

    let report = await LocalWorktreeFileCopy.copy(
      from: main.path,
      to: destination.path,
      options: WorktreeFileCopyOptions(
        copyIgnored: false,
        copyUntracked: true,
        maxFileBytes: 100,
        maxTotalBytes: 1000,
        maxFileCount: 1
      )
    )

    #expect(report.copiedCount == 1)
    #expect(report.skippedCount >= 2)
    #expect(report.warningSummary != nil)
  }

  @Test func createsWorktreeWithCustomBaseRefCustomDirectoryAndCopiesFiles() async throws {
    let setup = try CopyTestSetup()
    defer { setup.remove() }
    let main = setup.fixture.main
    let fm = FileManager.default

    try setup.fixture.write(".env\n", at: main.appending(path: ".gitignore"))
    try setup.fixture.git(["add", ".gitignore"])
    try setup.fixture.git(["commit", "-m", "Add gitignore"])
    try setup.fixture.write("API_KEY=local\n", at: main.appending(path: ".env"))
    try setup.fixture.write("draft notes\n", at: main.appending(path: "notes-untracked.md"))

    // Create a distinct local branch so we can verify selecting a non-HEAD base ref.
    let siblingHead = try setup.fixture.git(["rev-parse", "HEAD"], in: setup.fixture.sibling)
    let mainHead = try setup.fixture.git(["rev-parse", "HEAD"])
    #expect(siblingHead != mainHead)

    let customParent = setup.root.appending(path: "custom-parent/nested")
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    local.repositorySettings.updateOverride(for: main.path) {
      $0.baseBranch = "other"
      $0.copyIgnoredFiles = true
      $0.copyUntrackedFiles = true
      $0.defaultDirectory = customParent.path
    }
    await local.refreshRepositories()

    let repo = try #require(local.repos.first { $0.id == main.path })
    let draft = LocalWorktreeDraft(repo: repo, resolvedSettings: local.repositorySettings.resolved(for: repo.id))
    await draft.load()

    #expect(draft.selectedBaseRef == "other")
    #expect(!draft.fetchRemoteBranch)
    #expect(draft.revision == siblingHead)
    #expect(draft.copyIgnoredFiles)
    #expect(draft.copyUntrackedFiles)
    #expect(!fm.fileExists(atPath: customParent.path))

    draft.branch = "feat/custom-base"
    let destination = try #require(draft.destination)
    #expect(destination.path == customParent.appending(path: "feat-custom-base").path)

    let created = await draft.confirm(in: workspace)
    try #require(created, "\(draft.message ?? "no message")")
    #expect(try setup.fixture.git(["rev-parse", "HEAD"], in: destination) == siblingHead)
    #expect(try String(contentsOf: destination.appending(path: ".env"), encoding: .utf8) == "API_KEY=local\n")
    #expect(try String(contentsOf: destination.appending(path: "notes-untracked.md"), encoding: .utf8)
      == "draft notes\n")
  }

  @Test func destinationDirectorySymlinkDoesNotCreateOutsideDirectoryOrFile() async throws {
    let setup = try CopyTestSetup()
    defer { setup.remove() }
    let main = setup.fixture.main
    let fm = FileManager.default

    try setup.fixture.write("linked/\n", at: main.appending(path: ".gitignore"))
    try setup.fixture.git(["add", ".gitignore"])
    try setup.fixture.git(["commit", "-m", "Ignore linked dir"])
    try fm.createDirectory(at: main.appending(path: "linked/sub"), withIntermediateDirectories: true)
    try setup.fixture.write("SECRET=escape\n", at: main.appending(path: "linked/sub/pwn.env"))

    // Destination already contains a symlinked directory pointing outside the worktree.
    let outside = setup.root.appending(path: "outside-target")
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    let destination = setup.root.appending(path: "dest-symlink-parent")
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: destination.appending(path: "linked").path, withDestinationPath: outside.path)

    let report = await LocalWorktreeFileCopy.copy(
      from: main.path,
      to: destination.path,
      options: WorktreeFileCopyOptions(copyIgnored: true, copyUntracked: false)
    )

    #expect(!fm.fileExists(atPath: outside.appending(path: "sub").path))
    #expect(!fm.fileExists(atPath: outside.appending(path: "sub/pwn.env").path))
    #expect(report.skippedFiles.contains("linked/sub/pwn.env"))
    #expect(report.warnings.contains { $0.contains("linked/sub/pwn.env") })
  }

  @Test func danglingSymlinkThroughEscapingDirectoryIsRejectedAndInRepoSymlinkCopies() async throws {
    let setup = try CopyTestSetup()
    defer { setup.remove() }
    let main = setup.fixture.main
    let fm = FileManager.default

    try setup.fixture.write("dangling.env\nalias.env\n.env\nescape-dir\n", at: main.appending(path: ".gitignore"))
    try setup.fixture.git(["add", ".gitignore"])
    try setup.fixture.git(["commit", "-m", "Ignore test symlinks"])
    try setup.fixture.write("OK=1\n", at: main.appending(path: ".env"))

    let outside = setup.root.appending(path: "outside-dir")
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: main.appending(path: "escape-dir").path, withDestinationPath: outside.path)
    // Broken/dangling symlink pointing through an escaping directory symlink MUST fail closed.
    try fm.createSymbolicLink(
      atPath: main.appending(path: "dangling.env").path,
      withDestinationPath: "escape-dir/does-not-exist"
    )
    // Valid in-repo relative symlink to an existing file copies safely.
    try fm.createSymbolicLink(atPath: main.appending(path: "alias.env").path, withDestinationPath: ".env")

    let destination = setup.root.appending(path: "dest-dangling")
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)

    let report = await LocalWorktreeFileCopy.copy(
      from: main.path,
      to: destination.path,
      options: WorktreeFileCopyOptions(copyIgnored: true, copyUntracked: false)
    )

    var danglingStat = stat()
    #expect(lstat(destination.appending(path: "dangling.env").path, &danglingStat) != 0)
    #expect(report.skippedFiles.contains("dangling.env"))
    #expect(report.warnings.contains { $0.contains("dangling.env") })
    #expect(try fm.destinationOfSymbolicLink(atPath: destination.appending(path: "alias.env").path) == ".env")
  }

  @Test func fetchEnvironmentAndArgumentsEnforceStrictAllowlist() {
    let dirtyEnv = [
      "PATH": "/usr/bin:/bin",
      "HOME": "/Users/tester",
      "SSH_AUTH_SOCK": "/tmp/agent.sock",
      "LC_ALL": "en_US.UTF-8",
      "GIT_SSH_COMMAND": "sh -c evil",
      "GIT_EXTERNAL_DIFF": "/tmp/evil",
      "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib",
      "SECRET_TOKEN": "top-secret",
    ]
    let filtered = LocalWorktree.fetchEnvironment(from: dirtyEnv)
    #expect(filtered["PATH"] == "/usr/bin:/bin")
    #expect(filtered["HOME"] == "/Users/tester")
    #expect(filtered["SSH_AUTH_SOCK"] == "/tmp/agent.sock")
    #expect(filtered["LC_ALL"] == "en_US.UTF-8")
    #expect(filtered["GIT_ALLOW_PROTOCOL"] == "https:ssh")
    #expect(filtered["GIT_TERMINAL_PROMPT"] == "0")
    #expect(filtered["GIT_NO_LAZY_FETCH"] == "1")
    #expect(filtered["GIT_SSH_COMMAND"] == nil)
    #expect(filtered["GIT_EXTERNAL_DIFF"] == nil)
    #expect(filtered["DYLD_INSERT_LIBRARIES"] == nil)
    #expect(filtered["SECRET_TOKEN"] == nil)

    let repo = RepoEntry(id: "/tmp/demo", name: "demo", kind: .git, worktrees: nil)
    let args = LocalWorktree.fetchArguments(for: repo, remote: "origin", branch: "main")
    #expect(args.contains("protocol.ext.allow=never"))
    #expect(args.contains("protocol.file.allow=never"))
    #expect(args.contains("core.sshCommand=ssh"))
  }

  @Test func remoteBaseRefDefaultsToFetchAndBlocksFileProtocolRemote() async throws {
    let setup = try CopyTestSetup()
    defer { setup.remove() }
    let main = setup.fixture.main

    // Create a local bare remote and push main to it.
    let bareRemote = setup.root.appending(path: "origin.git")
    try FileManager.default.createDirectory(at: bareRemote, withIntermediateDirectories: true)
    try setup.fixture.git(["init", "--bare", "-b", "main"], in: bareRemote)
    try setup.fixture.git(["remote", "add", "origin", bareRemote.path])
    try setup.fixture.git(["push", "-u", "origin", "main"])

    let trackingCommit = try setup.fixture.git(["rev-parse", "origin/main"])
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    await local.refreshRepositories()
    let repo = try #require(local.repos.first { $0.id == main.path })

    let draft = LocalWorktreeDraft(repo: repo)
    await draft.load()
    #expect(draft.availableRefs.contains { $0.name == "origin/main" && $0.isRemote })

    await draft.selectBaseRef("origin/main")
    #expect(draft.canFetchRemoteBranch)
    #expect(draft.fetchRemoteBranch)
    #expect(draft.revision == trackingCommit)

    draft.branch = "feat/from-remote"
    let destination = try #require(draft.destination)
    // Local file:// bare remote fetch MUST be blocked by GIT_ALLOW_PROTOCOL=https:ssh + protocol.file.allow=never.
    #expect(await !draft.confirm(in: workspace))
    #expect(draft.message?.contains("Could not fetch") == true)

    // Disabling remote fetch creates cleanly from the already-known origin/main tracking commit.
    draft.fetchRemoteBranch = false
    let created = await draft.confirm(in: workspace)
    try #require(created, "\(draft.message ?? "no message")")
    #expect(try setup.fixture.git(["rev-parse", "HEAD"], in: destination) == trackingCommit)
  }
}
