import Darwin
import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Google Antigravity (`agy`) in a Workspace tab must always carry the Gemini mark while it runs interactively.
/// The argv shapes below were observed on a real Mac (paths and prompts scrubbed).
@Suite(.timeLimit(.minutes(5)))
struct AgyClassificationTests {
  nonisolated static let agyPath = "/Users/example/.local/bin/agy"
  nonisolated static let conversation = "f4d84b4a-9823-4449-b79a-2c7a4fe184b8"

  nonisolated static let interactive: [[String]] = [
    ["agy"],
    ["agy", "--conversation=\(conversation)"],
    [
      "agy", "--dangerously-skip-permissions", "--add-dir", "/Users/example/briefs/task/evidence",
      "--model", "gemini-4-neon-xhigh", "--effort", "xhigh", "--prompt-interactive",
      "# Task brief\n\n## Goal\n- Fix the build.\n- Run `agy --help` only if you are stuck.\n\nmodels update mcp\n",
    ],
    ["agy", "--add-dir", "/private/tmp/scratchpad", "-i", "Take over this thread.\n\n## Background\n- Read first."],
  ]

  @Test(arguments: interactive)
  func interactiveShapesAreGemini(_ argv: [String]) {
    let result = LocalTitleProcess.classify(executablePath: Self.agyPath, arguments: argv)
    #expect(result.executable == "agy")
    #expect(result.agent == .gemini)
  }

  @Test func equalsFormConversationIsTheResumedID() {
    let result = LocalTitleProcess.classify(
      executablePath: Self.agyPath, arguments: ["agy", "--conversation=\(Self.conversation)"]
    )
    #expect(result.resumedGeminiID == Self.conversation)
  }

  @Test(arguments: [
    ["agy", "-p", "hi"], ["agy", "--print", "hi"], ["agy", "--prompt", "hi"], ["agy", "--prompt=hi"],
    ["agy", "--help"], ["agy", "--version"], ["agy", "mcp", "list"], ["agy", "models"], ["agy", "update"],
    ["agy", "--add-dir", "/tmp/x", "models"],
  ])
  func nonInteractiveShapesStayCommands(_ argv: [String]) {
    let result = LocalTitleProcess.classify(executablePath: Self.agyPath, arguments: argv)
    #expect(result.executable == "agy-command")
    #expect(result.agent == nil)
  }

  /// `tamok-keeper --managed-shell` runs `/bin/zsh -i -c 'cd <dir> && agy …'`; zsh execs `agy` as the last command
  /// of the list, so the tab's foreground job is `agy` with its own argv, and the wrapper shell is not an agent.
  @Test func managedShellWrapperIsAShellAndItsExecedAgyIsGemini() {
    let wrapper = LocalTitleProcess.classify(
      executablePath: "/bin/zsh", arguments: ["/bin/zsh", "-i", "-c", "cd /Users/example/dev/app && agy --add-dir /x"]
    )
    #expect(wrapper.agent == nil)
    let execed = LocalTitleProcess.classify(executablePath: Self.agyPath, arguments: ["agy", "--add-dir", "/x"])
    #expect(execed.agent == .gemini)
  }

  /// `agy` updates itself by replacing its binary. Every `agy` started before the update then runs from an unlinked
  /// file, `proc_pidpath` fails with ENOENT, and the tab lost its Gemini mark. The exec path the kernel recorded in
  /// the process arguments still names `agy`.
  @Test func agyWhoseBinaryWasReplacedStillClassifiesAsGemini() throws {
    let sandbox = try Self.sandbox()
    defer { try? FileManager.default.removeItem(at: sandbox) }
    let agy = sandbox.appending(path: "agy")
    try FileManager.default.copyItem(atPath: "/bin/zsh", toPath: agy.path)
    let process = try Self.launch(agy, ["-f", "-c", "sleep 30; :"])
    defer { process.terminate() }
    try FileManager.default.removeItem(at: agy)
    #expect(process.isRunning)

    let pid = process.processIdentifier
    let path = try #require(LocalTitleProcess.executableIdentity(of: pid))
    #expect(URL(filePath: path).lastPathComponent == "agy")
    let result = LocalTitleProcess.classify(executablePath: path, arguments: LocalTitleProcess.arguments(of: pid))
    #expect(result.agent == .gemini)
  }

  /// A long `--prompt-interactive` brief must not push argv past the reader's cap (the kernel allows `ARG_MAX`).
  @Test func longInteractiveBriefIsStillRead() throws {
    let brief = String(repeating: "Step: read the brief, then work.\n", count: 9000)
    #expect(brief.utf8.count > 256 * 1024)
    let process = try Self.launch(URL(filePath: "/bin/zsh"), ["-f", "-c", "sleep 30; :", brief])
    defer { process.terminate() }
    #expect(process.isRunning)

    let argv = try #require(LocalTitleProcess.arguments(of: process.processIdentifier))
    #expect(argv.last == brief)
  }

  /// A job started by a relative path (`./claude`) records a relative exec path; its argv must still be read.
  @Test func relativeExecPathStillYieldsArguments() throws {
    let process = try Self.launch(URL(filePath: "/bin/sh"), ["-c", "cd /bin && exec ./sleep 30"]) {
      $0 == ["./sleep", "30"]
    }
    defer { process.terminate() }
    #expect(LocalTitleProcess.arguments(of: process.processIdentifier) == ["./sleep", "30"])
    #expect(LocalTitleProcess.executableIdentity(of: process.processIdentifier) == "/bin/sleep")
  }

  private static func sandbox() throws -> URL {
    let url = URL(filePath: "/private/tmp/tamok-agy-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// Starts `executable` and waits until its argv satisfies `ready` (by default: it has exec'd with `arguments`).
  private static func launch(
    _ executable: URL, _ arguments: [String], until ready: (([String]?) -> Bool)? = nil
  ) throws -> Process {
    let ready = ready ?? { $0?.count == arguments.count + 1 }
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    for _ in 0 ..< 100 where !ready(LocalTitleProcess.arguments(of: process.processIdentifier)) {
      usleep(10000)
    }
    return process
  }
}
