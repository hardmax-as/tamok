import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Host git runs with a complete, controlled environment: variables inherited from the host's own environment
/// can never redirect discovery, reads or a commit to another repository, index or config.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct GitEnvironmentTests {
  @Test func onlyTheUsersHomeIdentityAndAgentsAreKept() {
    let host = [
      "HOME": "/Users/example", "USER": "example", "PATH": "/usr/bin:/bin", "SSH_AUTH_SOCK": "/tmp/agent.sock",
      "GNUPGHOME": "/Users/example/.gnupg", "GIT_DIR": "/elsewhere/.git", "GIT_WORK_TREE": "/elsewhere",
      "GIT_INDEX_FILE": "/elsewhere/index", "GIT_COMMON_DIR": "/elsewhere/.git", "GIT_CONFIG_COUNT": "1",
      "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": "/elsewhere/hooks", "GIT_CONFIG_GLOBAL": "/x",
      "GIT_CONFIG_PARAMETERS": "'core.pager=x'", "GIT_EXEC_PATH": "/elsewhere/libexec", "GIT_PAGER": "less",
      "XDG_CONFIG_HOME": "/elsewhere/config", "DYLD_INSERT_LIBRARIES": "/elsewhere/lib.dylib",
    ]
    let environment = GitEnvironment.make(GitCommand.controls, host: host)
    #expect(environment["HOME"] == "/Users/example" && environment["SSH_AUTH_SOCK"] == "/tmp/agent.sock")
    #expect(environment["GNUPGHOME"] == "/Users/example/.gnupg" && environment["PATH"] == "/usr/bin:/bin")
    #expect(environment["GIT_PAGER"] == "cat", "controls win over the host")
    let inherited = Set(environment.keys).subtracting(GitCommand.controls.keys)
    #expect(inherited.isSubset(of: GitEnvironment.kept))
    #expect(environment["GIT_DIR"] == nil && environment["GIT_WORK_TREE"] == nil)
    #expect(environment["GIT_INDEX_FILE"] == nil && environment["GIT_CONFIG_COUNT"] == nil)
    #expect(environment["XDG_CONFIG_HOME"] == nil && environment["DYLD_INSERT_LIBRARIES"] == nil)
  }

  /// `/usr/bin/git` fails when `DEVELOPER_DIR` names a folder that is gone, and works without the variable.
  @Test func theHostsXcodeIsKeptOnlyWhileItExists() {
    let present = GitEnvironment.make(GitCommand.controls, host: ["DEVELOPER_DIR": "/usr"])
    #expect(present["DEVELOPER_DIR"] == "/usr")
    let gone = GitEnvironment.make(GitCommand.controls, host: ["DEVELOPER_DIR": "/nonexistent/Xcode.app"])
    #expect(gone["DEVELOPER_DIR"] == nil)
  }

  /// The default read limit is the one `GitCommand` documents; fixture mode passes its own.
  @Test func theReadLimitDefaultsToGitCommandsAndCanBeRaised() {
    #expect(ChangesService().gitReadLimit == GitCommand.readTimeout)
    #expect(ChangesService(gitReadLimit: .seconds(30)).gitReadLimit == .seconds(30))
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func aReadAndACommitStayInTheSelectedRepositoryDespiteRedirectingVariables() async throws {
    let repo = try await ThrowawayRepo.make(withOrigin: false)
    let decoy = try await ThrowawayRepo.make(withOrigin: false)
    defer {
      repo.delete()
      decoy.delete()
    }
    let decoyHead = try await decoy.head()
    let decoyIndex = try Data(contentsOf: URL(fileURLWithPath: decoy.root + "/.git/index"))
    // The environment tamok-host was started from names the decoy's repository, work tree and index.
    var host = ProcessInfo.processInfo.environment
    host["GIT_DIR"] = decoy.root + "/.git"
    host["GIT_WORK_TREE"] = decoy.root
    host["GIT_INDEX_FILE"] = decoy.root + "/.git/index"
    host["GIT_CONFIG_COUNT"] = "1"
    host["GIT_CONFIG_KEY_0"] = "user.email"
    host["GIT_CONFIG_VALUE_0"] = "redirected@example.com"
    let runner = RecordingRunner()
    let service = ChangesService(runner: runner, hostEnvironment: host)
    try repo.write("a.txt", "one\nTWO\nthree\n")

    let changes = try await service.changes(for: repo.session())
    #expect(changes.files.map(\.path) == ["a.txt"])
    try await service.commit(
      for: repo.session(), message: "feat: selected repo", paths: ["a.txt"], confirmDefaultBranch: false
    )
    #expect(try await repo.lastCommitFiles() == ["a.txt"])
    #expect(try await repo.git(["log", "-1", "--format=%ae"]).trimmingCharacters(in: .newlines) == "test@example.com")
    #expect(try await decoy.head() == decoyHead, "the decoy repository is untouched")
    #expect(try Data(contentsOf: URL(fileURLWithPath: decoy.root + "/.git/index")) == decoyIndex)

    // Discovery starts at the session's folder; every later call runs in the worktree root it found.
    try checkRequests(runner.requests, host: host, repo: repo)
  }

  private func checkRequests(_ requests: [CommandRequest], host: [String: String], repo: ThrowawayRepo) throws {
    let expected = GitEnvironment.make(GitCommand.controls, host: host)
    let resolved = try #require(realpath(repo.root, nil))
    defer { free(resolved) }
    let root = String(cString: resolved)
    #expect(requests.count > 2)
    var staged: [String] = []
    for request in requests {
      #expect(!request.inheritsEnvironment)
      var environment = request.environment
      // The commit's own temporary index: set by the host for preparing and committing the selection, never inherited.
      if let index = environment.removeValue(forKey: "GIT_INDEX_FILE") {
        #expect(index.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect((index as NSString).lastPathComponent.hasPrefix("tamok-commit-"))
        var arguments = request.arguments.dropFirst(2 + GitCommand.safety.count)
        if arguments.first == "-c" {
          let hook = URL(fileURLWithPath: index).deletingPathExtension().lastPathComponent
          #expect(Array(arguments.prefix(4)) == [
            "-c", "hook.\(hook).event=reference-transaction", "-c",
            "hook.\(hook).command=\(WorktreeWriter.verifyCommitBranch)",
          ])
          arguments = arguments.dropFirst(4)
          let destination = environment.removeValue(forKey: "TAMOK_COMMIT_BRANCH")
          let configured = environment.removeValue(forKey: "TAMOK_COMMIT_HOOK")
          #expect(destination == "refs/heads/feat/x" && configured == hook)
        }
        let operation = arguments.first ?? ""
        staged.append(operation)
        if operation == "commit" {
          let editor = environment.updateValue("true", forKey: "GIT_EDITOR")
          let binary = environment.removeValue(forKey: "TAMOK_COMMIT_GIT")
          let refusal = environment.removeValue(forKey: "TAMOK_COMMIT_REFUSAL")
          let expectedTree = environment.removeValue(forKey: "TAMOK_COMMIT_TREE")
          let tree = try #require(expectedTree)
          #expect(editor == WorktreeWriter.verifyCommitTree)
          #expect(binary == "/usr/bin/git")
          #expect([40, 64].contains(tree.count) && tree.allSatisfy(\.isHexDigit))
          #expect(refusal == index + ".refused")
        }
      }
      #expect(environment == expected)
      let directory = request.arguments.contains("--show-toplevel") ? repo.root : root
      #expect(Array(request.arguments.prefix(2)) == ["-C", directory], "\(request.arguments.prefix(4))")
    }
    #expect(staged == ["read-tree", "add", "write-tree", "commit"])
  }
}

/// `ProcessCommandRunner` that keeps every request.
private final class RecordingRunner: CommandRunner {
  private let log = Mutex<[CommandRequest]>([])

  var requests: [CommandRequest] {
    log.withLock { $0 }
  }

  func run(_ request: CommandRequest) async throws -> CommandResult {
    log.withLock { $0.append(request) }
    return try await ProcessCommandRunner().run(request)
  }
}
