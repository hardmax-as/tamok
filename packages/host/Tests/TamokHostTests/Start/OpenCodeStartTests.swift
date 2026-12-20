import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OpenCodeStartTests {
  static let help = """
  USAGE
    opencode <subcommand> [flags] [<directory>]
  FLAGS
    --prompt string         Prompt to use
  """

  @Test(arguments: [false, true])
  func confirmedRequestRunsOnceInTheChosenWorktree(newWorktree: Bool) async throws {
    let git = try await ThrowawayRepo.make(withOrigin: false)
    defer { git.delete() }
    let existing = git.base.appending(path: "existing tree").path
    try await git.git(["worktree", "add", "-b", "existing", existing])
    let repo = RepoEntry(id: git.root, name: "Fixture", kind: .git, worktrees: [
      WorktreeEntry(path: existing, branch: "existing", isMain: false),
    ])
    let binary = try Self.install(in: git.base)
    let runner = RecordingTerminal(binary: binary)
    let (terminal, _) = StartAdapterTests.cliSource("tmux", runner: runner)
    let world = try await StartWorld.make(fixtureMode: false, repo: repo, terminal: terminal)
    defer { world.cleanup() }
    await world.service.detectInstalledAgents { ExecutableLocator.find($0.rawValue, in: [git.base.path]) }
    // The recording terminal never reports the new pane as ready, so the brief is not sent.
    await world.service.useBriefWait(StartBriefWait(timeout: .zero, interval: .milliseconds(1)))
    let path = newWorktree ? git.root : existing
    let options = try await world.service.options(requestId: "places", repoId: git.root, path: path)
    #expect(options.supportsOpenCode == true)
    let target = try #require(options.targets.first)
    let output = git.base.appending(path: "received")
    #expect(!FileManager.default.fileExists(atPath: output.path))
    #expect(await world.audit.entries().isEmpty)

    let brief = "--auto 'two words' \"quoted\" 🌲\nsecond line\n\n"
    let request = StartSessionRequest(
      sourceId: target.sourceId, targetId: target.id,
      place: StartPlace(repoId: git.root, path: path, newBranch: newWorktree ? "feat/phone" : nil),
      agent: .opencode, brief: brief
    )
    let first = await world.service.start(request, requestId: "confirm", deviceId: world.device)
    #expect(first.sessionId != nil)
    #expect(first.error?.code == .adapterFailed && first.error?.noSessionInput == true)
    #expect(await world.service.start(request, requestId: "confirm", deviceId: world.device) == first)
    let cwd = newWorktree ? git.base.appending(path: "feat-phone").path : existing
    #expect(first.cwd == cwd)
    #expect(try await git.git(["branch", "--show-current"], in: cwd) == (newWorktree ? "feat/phone\n" : "existing\n"))
    let receivedCwd = try String(contentsOf: git.base.appending(path: "cwd"), encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    #expect(URL(fileURLWithPath: cwd).resolvingSymlinksInPath() == URL(fileURLWithPath: receivedCwd)
      .resolvingSymlinksInPath())
    #expect(try Data(contentsOf: output) == Data("\0".utf8))
    #expect(await world.audit.entries().filter { $0.result == "adapterFailed" }.count == 1)
  }

  @Test func missingOrUnsupportedExecutableRefusesBeforeLaunch() async throws {
    let world = try await StartWorld.make(fixtureMode: false)
    defer { world.cleanup() }
    let dir = world.directory
    let binary = try Self.install(in: dir)
    var request = world.request
    request.agent = .opencode
    func available() async throws -> Bool {
      try await world.service.options(requestId: "options", repoId: dir.path, path: dir.path).supportsOpenCode == true
    }
    await world.service.detectInstalledAgents { ExecutableLocator.find($0.rawValue, in: [dir.path]) }
    #expect(try await available())
    try FileManager.default.removeItem(at: binary)
    let missing = await world.service.start(request, requestId: "missing", deviceId: world.device)
    #expect(missing.error == WireError(code: .notSupported, message: "opencode is not installed on this host."))
    #expect(try await !available())

    _ = try Self.install(in: dir, help: "opencode run <message>")
    await world.service.detectInstalledAgents { ExecutableLocator.find($0.rawValue, in: [dir.path]) }
    #expect(try await !available())
    #expect(await world.service.start(request, requestId: "unsupported", deviceId: world.device).error?
      .code == .notSupported)
    #expect(try await world.source.discover().isEmpty)
  }

  @Test func openCodeAcceptsOnlyFreshStartsAndDefaultSettings() throws {
    #expect(try AgentLaunch(cwd: "/tmp", agent: .opencode, brief: "").arguments == ["opencode"])
    #expect(throws: WireError.self) {
      try AgentLaunch(cwd: "/tmp", agent: .opencode, brief: "", conversationId: UUID().uuidString)
    }
    #expect(throws: WireError.self) {
      try AgentLaunch(cwd: "/tmp", agent: .opencode, brief: "", settings: StartSettings(model: "opus"))
    }
  }

  private static func install(in directory: URL, help: String = help) throws -> URL {
    let binary = directory.appending(path: "opencode")
    let script = """
    #!/bin/sh
    if [ "$1" = "--help" ]; then
      printf '%s\\n' '\(help)'
      exit 0
    fi
    /bin/pwd -P > "${0%/*}/cwd"
    printf '%s\\0' "$@" >> "${0%/*}/received"
    """
    try script.write(to: binary, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    return binary.resolvingSymlinksInPath()
  }
}

/// Only the disposable binary can run. All terminal discovery reads return an empty listing.
private struct RecordingTerminal: CommandRunner {
  let binary: URL

  func run(_ request: CommandRequest) async throws -> CommandResult {
    let args = request.arguments
    guard args.contains("new-window") else { return .ok("") }
    guard let cwd = args.firstIndex(of: "-c"), let end = args.firstIndex(of: "--"),
          args.indices.contains(end + 1), args[end + 1] == binary.path,
          end == cwd + 2 else { throw SourceError.notSupported }
    let result = try await ProcessCommandRunner().run(CommandRequest(
      binary.path, Array(args.dropFirst(end + 2)), currentDirectory: args[cwd + 1]
    ))
    return result.status == 0 ? .ok("%1\n") : result
  }
}
