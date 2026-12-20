import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Owned by the calling test. Both the package checks and the native sheet use this Git layout.
struct WorktreeFixture {
  let root: URL
  let main: URL
  let sibling: URL

  init(root: URL) throws {
    self.root = root
    main = root.appending(path: "development/main checkout")
    sibling = root.appending(path: "trees/sibling")
    let fm = FileManager.default
    try fm.createDirectory(at: main, withIntermediateDirectories: true)
    try write(#"{"port":0}"#, at: root.appending(path: "config.json"))
    try git(["init", "-b", "main"])
    try write("committed", at: main.appending(path: "notes"))
    try git(["add", "notes"])
    try git(["commit", "-m", "First commit"])
    try git(["worktree", "add", "-b", "other", "--", sibling.path])
    try git(["commit", "--allow-empty", "-m", "Sibling tip"], in: sibling)
    try write("staged", at: main.appending(path: "notes"))
    try git(["add", "notes"])
    try write("dirty", at: main.appending(path: "notes"))
    try write("private", at: sibling.appending(path: "untracked"))
    let hook = main.appending(path: ".git/hooks/post-checkout")
    try write("#!/bin/sh\ntouch hook-ran\n", at: hook)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
  }

  func write(_ value: String, at file: URL) throws {
    try Data(value.utf8).write(to: file)
  }

  @discardableResult
  func git(_ arguments: [String], in directory: URL? = nil) throws -> String {
    // These commands create the fixture. Wait for Git to finish before reading the new checkout.
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = [
      "--no-optional-locks", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
      "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false", "-C", (directory ?? main).path,
    ] + arguments
    git.environment = [
      "HOME": root.path,
      "PATH": "/usr/bin:/bin",
      "GIT_CONFIG_NOSYSTEM": "1",
      "GIT_TERMINAL_PROMPT": "0",
    ]
    git.standardInput = FileHandle.nullDevice
    // A terminal another test opens meanwhile must not keep this pipe, or reading it waits for that terminal.
    let output = ProcessLaunch.pipe()
    git.standardOutput = output
    try git.run()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    git.waitUntilExit()
    try #require(git.terminationStatus == 0, "Fixture git \(arguments.first ?? "") failed")
    return try #require(String(bytes: bytes, encoding: .utf8)).trimmingCharacters(in: .newlines)
  }

  func inventory() throws -> [String] {
    try [git(["show-ref", "--heads"]), git(["worktree", "list", "--porcelain"])]
  }

  func checkOriginals() throws {
    #expect(try git(["symbolic-ref", "HEAD"]) == "refs/heads/main")
    #expect(try git(["show", ":notes"]) == "staged")
    #expect(try String(contentsOf: main.appending(path: "notes"), encoding: .utf8) == "dirty")
    #expect(try git(["symbolic-ref", "HEAD"], in: sibling) == "refs/heads/other")
    #expect(try String(contentsOf: sibling.appending(path: "untracked"), encoding: .utf8) == "private")
  }
}

/// zmx 0.8.1 creates logs/zmx.log on its version probe. List sessions in the verified fixture namespace.
struct WorktreeSessionInventory {
  private let executable: String
  private let environment: [String: String]

  init(_ backend: ZmxInstallation?, sockets: URL, environment: [String: String]) throws {
    let backend = try #require(backend)
    try #require(environment["ZMX_DIR"] == sockets.path && backend.directory.path == sockets.path)
    executable = backend.executable
    self.environment = environment
  }

  func names() throws -> [Substring] {
    let bytes = try #require(LocalCommand.read(executable, ["ls", "--short"], environment: environment))
    let output = try #require(String(bytes: bytes, encoding: .utf8))
    return output.split(separator: "\n")
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalWorktreeTests {
  struct Setup {
    let root = URL(filePath: "/private/tmp/t108-" + String(UUID().uuidString.prefix(8)))
    let domain = UUID().uuidString
    let fixture: WorktreeFixture
    let defaults: UserDefaults
    var sockets: URL {
      root.appending(path: "sockets")
    }

    init() throws {
      defaults = try #require(UserDefaults(suiteName: domain))
      try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
      )
      fixture = try WorktreeFixture(root: root)
    }

    var environment: [String: String] {
      ["ZMX_DIR": sockets.path, "HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path]
    }

    func workspace() -> Workspace {
      let local = LocalWorkspace(
        defaults: defaults,
        home: root,
        environment: environment,
        loginShell: root.appending(path: "capture-cwd").path, zmxCandidates: ZmxInstallation.candidates()
      )
      local.preferredBackend = .zmx
      return Workspace(defaults: defaults, local: local)
    }

    func draft(_ workspace: Workspace) async throws -> LocalWorktreeDraft {
      let local = try #require(workspace.local)
      await local.refresh()
      let draft = try LocalWorktreeDraft(repo: #require(local.repos.first { $0.id == fixture.main.path }))
      await draft.load()
      return draft
    }

    func remove() {
      ZmxTestCleanup.terminateAll(sockets: sockets, environment: environment, root: root)
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
  }

  @Test func createsOnceAtPreviewedCommitAndRediscoversSelection() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let fixture = setup.fixture
    let workspace = setup.workspace()
    let draft = try await setup.draft(workspace)
    draft.branch = "feature/notes"
    let path = try #require(draft.destination)
    #expect(path.path == fixture.sibling.deletingLastPathComponent().appending(path: "feature-notes").path)
    let pinned = try fixture.git(["rev-parse", "HEAD"])
    #expect(draft.revision == pinned)
    let sibling = try fixture.git(["rev-parse", "HEAD"], in: fixture.sibling)
    // Move main between preview and confirmation without disturbing its staged file.
    try fixture.git(["commit", "--allow-empty", "--only", "-m", "Main moved"])
    let moved = try fixture.git(["rev-parse", "HEAD"])
    #expect(moved != pinned && sibling != pinned)
    async let first = draft.confirm(in: workspace)
    async let second = draft.confirm(in: workspace)
    let results = await [first, second]
    #expect(results.filter(\.self).count == 1)
    #expect(await !draft.confirm(in: workspace))
    #expect(try fixture.git(["rev-parse", "HEAD"], in: path) == pinned)
    #expect(try fixture.git(["symbolic-ref", "HEAD"], in: path) == "refs/heads/feature/notes")
    #expect(try fixture.git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: path)
      == fixture.main.appending(path: ".git").path)
    #expect(try fixture.git(["rev-parse", "HEAD"]) == moved)
    #expect(try fixture.git(["rev-parse", "HEAD"], in: fixture.sibling) == sibling)
    #expect(try String(contentsOf: path.appending(path: "notes"), encoding: .utf8) == "committed")
    #expect(!FileManager.default.fileExists(atPath: path.appending(path: "hook-ran").path))
    #expect(workspace.local?.folder == path.path && workspace.local?.sessions.isEmpty == true)
    let before = try fixture.inventory()
    let reopened = setup.workspace()
    await reopened.start(restoring: nil)
    let local = try #require(reopened.local)
    await local.refresh()
    #expect(local.folder == path.path && local.sessions.isEmpty && local.terminal == nil)
    #expect(local.repos.first?.worktrees?.count == 3)
    #expect(local.repos.first?.worktrees?.contains { $0.path == path.path && $0.branch == draft.branch } == true)
    #expect(try fixture.inventory() == before)
    try fixture.checkOriginals()
  }

  @Test func cancelledPreviewAndCollisionsPreserveBothCheckouts() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let fixture = setup.fixture
    let savedShell = LocalShell(id: UUID(), folder: fixture.sibling.path)
    try setup.defaults.set(JSONEncoder().encode([savedShell]), forKey: "local.sessions")
    let workspace = setup.workspace()
    let baseline = try fixture.inventory()
    workspace.chooseFolder(fixture.main.path)
    do {
      let preview = try await setup.draft(workspace)
      preview.branch = "cancel/me"
      #expect(preview.destination != nil)
    }
    #expect(try fixture.inventory() == baseline)
    let draft = try await setup.draft(workspace)
    for name in ["other", "sibling", "empty", "file", "dangling", "invalid..name"] {
      draft.branch = name
      let path = try #require(draft.destination)
      switch name {
      case "empty": try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
      case "file": try fixture.write("preserve", at: path)
      case "dangling": try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "absent")
      default: break
      }
      #expect(await !draft.confirm(in: workspace))
      #expect(draft.message != nil)
      #expect(try fixture.inventory() == baseline)
      #expect(workspace.local?.folder == fixture.main.path && workspace.local?.sessions == [savedShell])
    }
    let parent = fixture.sibling.deletingLastPathComponent()
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted()
      == ["dangling", "empty", "file", "sibling"])
    #expect(try String(contentsOf: parent.appending(path: "file"), encoding: .utf8) == "preserve")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: parent.appending(path: "dangling").path)
      == "absent")
    try fixture.checkOriginals()
  }

  @Test func missingRegisteredDestinationKeepsItsGitIdentity() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let fixture = setup.fixture
    let missing = fixture.sibling.deletingLastPathComponent().appending(path: "offline")
    try fixture.git(["worktree", "add", "-b", "reserved", "--", missing.path])
    try FileManager.default.moveItem(at: missing, to: setup.root.appending(path: "moved"))
    let baseline = try fixture.inventory()
    let workspace = setup.workspace()
    let draft = try await setup.draft(workspace)
    draft.branch = "offline"
    #expect(await !draft.confirm(in: workspace))
    #expect(draft.message?.contains("registered path") == true, "\(draft.message ?? "no message")")
    #expect(!FileManager.default.fileExists(atPath: missing.path))
    #expect(try fixture.inventory() == baseline)
    try fixture.checkOriginals()
  }

  @Test func firstExternalWorktreeCreatesParentOnlyOnConfirmation() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let fixture = setup.fixture
    try fixture.git(["worktree", "move", fixture.sibling.path, fixture.main.appending(path: "nested").path])
    let parent = URL(filePath: fixture.main.path + "-worktrees")
    let workspace = setup.workspace()
    let draft = try await setup.draft(workspace)
    draft.branch = "topic/first"
    #expect(!FileManager.default.fileExists(atPath: parent.path))
    let expected = parent.appending(path: "topic-first")
    #expect(draft.destination?.path == expected.path)
    try #require(await draft.confirm(in: workspace), "\(draft.message ?? "no message")")
    #expect(try fixture.git(["symbolic-ref", "HEAD"], in: expected) == "refs/heads/topic/first")
    #expect(workspace.local?.selectedRepository?.id == fixture.main.path)
  }

  @Test func checkoutFailurePreservesCreatedRefAndAllowsAnotherName() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let fixture = setup.fixture
    let workspace = setup.workspace()
    let attributes = fixture.main.appending(path: ".git/info/attributes")
    try fixture.write("notes filter=fixture\n", at: attributes)
    try fixture.git(["config", "filter.fixture.smudge", "touch filter-ran"])
    try fixture.git(["config", "filter.fixture.required", "true"])
    let draft = try await setup.draft(workspace)
    draft.branch = "incomplete"
    #expect(await !draft.confirm(in: workspace))
    #expect(draft.message?.contains("branch exists") == true, "\(draft.message ?? "no message")")
    #expect(try fixture.git(["rev-parse", "refs/heads/incomplete"]) == draft.revision)
    #expect(await !draft.confirm(in: workspace))
    #expect(workspace.local?.sessions.isEmpty == true)
    try fixture.write("", at: attributes)
    draft.branch = "retry"
    #expect(await draft.confirm(in: workspace))
    #expect(try fixture.git(["rev-parse", "refs/heads/incomplete"]) == draft.revision)
    #expect(!FileManager.default.fileExists(atPath: fixture.main.appending(path: "filter-ran").path))
    try fixture.checkOriginals()
  }

  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func newTerminalRunsAtCreatedPath() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let fixture = setup.fixture
    let executable = setup.root.appending(path: "capture-cwd")
    try fixture.write("#!/bin/sh\necho start >> \"$HOME/starts\"\n/bin/pwd -P > terminal-directory\n", at: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    try FileManager.default.createDirectory(at: setup.sockets, withIntermediateDirectories: false)
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    let inventory: WorktreeSessionInventory
    do {
      let cancelled = try await setup.draft(workspace)
      cancelled.branch = "cancel-me"
      inventory = try WorktreeSessionInventory(local.backend, sockets: setup.sockets, environment: setup.environment)
      try #require(try inventory.names().isEmpty)
    }
    try #require(try inventory.names().isEmpty)
    let draft = try await setup.draft(workspace)
    draft.branch = "terminal"
    async let first = draft.confirm(in: workspace)
    async let duplicate = draft.confirm(in: workspace)
    let results = await [first, duplicate]
    try #require(results.filter(\.self).count == 1)
    let starts = setup.root.appending(path: "starts")
    defer { local.detach() }
    let path = try #require(draft.destination)
    let proof = path.appending(path: "terminal-directory")
    // Confirm auto-opens the first terminal once at the created worktree path.
    let deadline = ContinuousClock.now + .seconds(60)
    while (try? String(contentsOf: proof, encoding: .utf8))?.hasSuffix("\n") != true,
          ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(40))
    }
    #expect(try String(contentsOf: proof, encoding: .utf8) == path.path + "\n")
    #expect(try String(contentsOf: starts, encoding: .utf8) == "start\n")
    #expect(workspace.localShell(workspace.selection)?.folder == path.path)
  }
}
