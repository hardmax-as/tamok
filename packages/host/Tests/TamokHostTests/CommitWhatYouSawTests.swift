import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Commit takes the ticked files as the user saw them, against real git in throwaway repositories: every listed file
/// carries a version, a file that changed since it was seen refuses the whole commit, and the commit names itself.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CommitWhatYouSawTests {
  let service = ChangesService()

  private func versions(_ changes: WorktreeChanges) -> [String: String] {
    Dictionary(uniqueKeysWithValues: changes.files.compactMap { file in file.version.map { (file.path, $0) } })
  }

  @Test func everyListedFileHasAVersionThatChangesWhenTheFileDoes() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await ChangesGitTests.dirty(repo)
    let first = try await service.changes(for: repo.session())
    let seen = versions(first)
    #expect(Set(seen.keys) == ["a.txt", "gone.txt", "new.txt", "renamed.txt"])
    #expect(seen["gone.txt"] == FileVersion.absent)
    #expect(first.head?.subject == "init")
    #expect(first.head?.hash.allSatisfy(\.isHexDigit) == true)

    let unchanged = try await service.changes(for: repo.session())
    #expect(versions(unchanged) == seen, "reading again changes nothing")
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let rewritten = try await service.changes(for: repo.session())
    #expect(versions(rewritten)["a.txt"] != seen["a.txt"], "even the same text written again is a new version")
    #expect(versions(rewritten)["new.txt"] == seen["new.txt"])
  }

  @Test func aFileThatChangedSinceItWasSeenRefusesTheWholeCommit() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await ChangesGitTests.dirty(repo)
    let seen = try await versions(service.changes(for: repo.session()))
    let before = try await repo.head()
    try repo.write("a.txt", "the agent wrote this after you looked\n")

    let error = await #expect(throws: WireError.self) {
      try await service.commit(
        for: repo.session(), message: "feat: two", paths: ["a.txt", "new.txt"], versions: seen,
        confirmDefaultBranch: false
      )
    }
    #expect(error?.code == .refused)
    #expect(error?.message.hasPrefix("a.txt changed since you saw it") == true)
    #expect(try await repo.head() == before, "nothing was committed")
    let status = try await repo.git(["status", "--porcelain"])
    #expect(status.contains("?? new.txt"), "the real index is untouched: new.txt is still untracked")
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func theSeenVersionsAreCommittedAndOtherStagedChangesStayStaged() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await ChangesGitTests.dirty(repo)
    try repo.write("staged.txt", "staged but not ticked\n")
    try await repo.git(["add", "staged.txt"])
    let seen = try await versions(service.changes(for: repo.session()))

    let message = "feat: tick three\n\n# Keep this line when the host supplies the message."
    try await service.commit(
      for: repo.session(), message: message, paths: ["a.txt", "new.txt", "renamed.txt"],
      versions: seen, confirmDefaultBranch: false
    )
    #expect(try await repo.lastCommitFiles() == ["a.txt", "new.txt", "old.txt", "renamed.txt"])
    let after = try await service.changes(for: repo.session())
    #expect(after.files.map(\.path) == ["gone.txt", "staged.txt"])
    #expect(after.head?.subject == "feat: tick three")
    #expect(try await repo.git(["log", "-1", "--format=%B"]).trimmingCharacters(in: .newlines) == message)
    let cached = try await repo.git(["diff", "--cached", "--name-only"])
    #expect(cached.split(separator: "\n") == ["staged.txt"], "the index holds the committed files as committed")
  }

  @Test func anIndependentCommitAfterReadTreeKeepsItsContentAndStagedEdits() async throws {
    let repo = try await ThrowawayRepo.make(withOrigin: false)
    defer { repo.delete() }
    try repo.write("a.txt", "phone edit\n")
    let seen = try await versions(service.changes(for: repo.session()))
    let runner = InterveningCommit(repo: repo)
    let concurrent = ChangesService(runner: runner)

    let error = await #expect(throws: WireError.self) {
      try await concurrent.commit(
        for: repo.session(), message: "phone commit", paths: ["a.txt"], versions: seen, confirmDefaultBranch: false
      )
    }
    #expect(error?.code == .refused)
    let cliHead = try #require(await runner.cliHead)
    #expect(try await repo.head() == cliHead)
    #expect(try await repo.git(["diff", "--name-only"]).contains("a.txt"))
    #expect(try await repo.git(["show", "HEAD:old.txt"]) == "committed by CLI\n")
    #expect(try await repo.git(["diff", "--cached", "--name-only"]) == "gone.txt\n")
    #expect(try await repo.git(["show", ":gone.txt"]) == "independently staged\n")
    #expect(try String(contentsOfFile: repo.root + "/gone.txt", encoding: .utf8) == "later unstaged edit\n")
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable), arguments: [false, true])
  func switchingToMainAtTheSameCommitRefusesThePhoneCommit(afterEditor: Bool) async throws {
    let repo = try await ThrowawayRepo.make(withOrigin: false)
    defer { repo.delete() }
    let original = try await repo.head()
    try repo.write("a.txt", "phone edit\n")
    try repo.write("old.txt", "independent staged edit\n")
    try await repo.git(["add", "--", "old.txt"])
    let seen = try await versions(service.changes(for: repo.session()))
    let concurrent: ChangesService
    if afterEditor {
      // A separate CLI can switch even after the phone has verified its tree in the editor.
      let hooks = repo.base.appending(path: "hooks")
      try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
      let hook = hooks.appending(path: "commit-msg")
      let script = """
      #!/bin/sh
      unset GIT_INDEX_FILE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
      exec /usr/bin/git switch -q main

      """
      try script.write(to: hook, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
      try await repo.git(["config", "core.hooksPath", hooks.path])
      concurrent = service
    } else {
      concurrent = ChangesService(runner: SwitchingBranch(repo: repo))
    }

    let error = await #expect(throws: WireError.self) {
      try await concurrent.commit(
        for: repo.session(), message: "phone commit", paths: ["a.txt"], versions: seen, confirmDefaultBranch: false
      )
    }
    #expect(error?.code == .refused)
    #expect(try await repo.git(["branch", "--show-current"]) == "main\n")
    #expect(try await repo.head() == original)
    #expect(try await repo.git(["rev-parse", "feat/x"]) == original + "\n")
    #expect(try await repo.git(["diff", "--cached", "--name-only"]) == "old.txt\n")
    #expect(try await repo.git(["diff", "--name-only"]) == "a.txt\n")
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func aCommitIntoAnUnbornBranchStartsFromAnEmptyTree() async throws {
    let base = URL(fileURLWithPath: "/tmp/tamok-changes-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let repo = ThrowawayRepo(base: base, root: base.appending(path: "repo").path, origin: "")
    try await repo.git(["init", "-q", "-b", "feat/new", repo.root], in: base.path)
    for (key, value) in [
      ("user.name", "Tamok Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false"),
      ("core.hooksPath", "/dev/null"),
    ] {
      try await repo.git(["config", key, value])
    }
    try repo.write("first.txt", "first\n")
    try repo.write("later.txt", "later\n")
    let first = try await service.changes(for: repo.session(branch: "feat/new"))
    #expect(first.head == nil)
    try await service.commit(
      for: repo.session(branch: "feat/new"), message: "first", paths: ["first.txt"], versions: versions(first),
      confirmDefaultBranch: false
    )
    #expect(try await repo.lastCommitFiles() == ["first.txt"])
    #expect(try await service.changes(for: repo.session(branch: "feat/new")).files.map(\.path) == ["later.txt"])
  }
}

/// `commitFiles` over a real server: an audited commit like `commit`, refused with its reason when a file changed.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CommitFilesHostTests {
  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func aChangedFileIsRefusedAndTheSeenOnesAreCommittedAndAudited() async throws {
    let worktrees = ChangesHostTests.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    let host = try await TestHost.start(changes: worktrees.service())
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    try await client.send(.readChanges(requestId: "r1", sessionId: "fixture:auth"))
    let read = try await client.receive(timeout: ChangesHostTests.gitWriteTimeout) { $0.worktreeChanges }
    let files = read.files.filter { $0.path.hasPrefix("src/middleware/") }.compactMap { file in
      file.version.map { CommitFile(path: file.path, version: $0) }
    }
    #expect(files.count == 2)
    let auth = URL(fileURLWithPath: worktrees.root).appending(path: "src/middleware/auth.ts")
    let original = try Data(contentsOf: auth)
    try Data("changed after the phone read it\n".utf8).write(to: auth)
    try await client.send(.commitFiles(
      requestId: "w1", sessionId: "fixture:auth", message: "feat: seen", files: files, confirmDefaultBranch: false
    ))
    #expect(try await client.receive(timeout: ChangesHostTests.gitWriteTimeout) { $0.writeResult("w1") }?.code
      == .refused)

    try original.write(to: auth)
    try await client.send(.readChanges(requestId: "r2", sessionId: "fixture:auth"))
    let again = try await client.receive(timeout: ChangesHostTests.gitWriteTimeout) { $0.worktreeChanges }
    let fresh = again.files.filter { $0.path.hasPrefix("src/middleware/") }.compactMap { file in
      file.version.map { CommitFile(path: file.path, version: $0) }
    }
    try await client.send(.commitFiles(
      requestId: "w2", sessionId: "fixture:auth", message: "feat: seen", files: fresh, confirmDefaultBranch: false
    ))
    let frames = try await client.receive(timeout: ChangesHostTests.gitWriteTimeout) {
      $0.contains { $0.writeResult("w2") != nil }
    }
    #expect(frames.last?.writeResult("w2") == .some(nil))
    #expect(frames.compactMap(\.worktreeChanges).last?.head?.subject == "feat: seen")
    let audit = await host.runtime.audit.outcomes()
    #expect(audit.map(\.kind) == [.commit, .commit])
    #expect(audit.map(\.result) == ["refused", "ok"])
  }
}

/// Complete a real CLI commit between the phone's index preparation and its next command.
private actor InterveningCommit: CommandRunner {
  let repo: ThrowawayRepo
  private(set) var cliHead: String?

  init(repo: ThrowawayRepo) {
    self.repo = repo
  }

  func run(_ request: CommandRequest) async throws -> CommandResult {
    let result = try await ProcessCommandRunner().run(request)
    if result.status == 0, request.arguments.contains("read-tree"), request.environment["GIT_INDEX_FILE"] != nil {
      try repo.write("old.txt", "committed by CLI\n")
      try await repo.git(["commit", "--only", "-qm", "CLI commit", "--", "old.txt"])
      cliHead = try await repo.head()
      try repo.write("gone.txt", "independently staged\n")
      try await repo.git(["add", "--", "gone.txt"])
      try repo.write("gone.txt", "later unstaged edit\n")
    }
    return result
  }
}

private struct SwitchingBranch: CommandRunner {
  let repo: ThrowawayRepo

  func run(_ request: CommandRequest) async throws -> CommandResult {
    let result = try await ProcessCommandRunner().run(request)
    if result.status == 0, request.arguments.contains("read-tree"), request.environment["GIT_INDEX_FILE"] != nil {
      try await repo.git(["switch", "--quiet", "main"])
    }
    return result
  }
}
