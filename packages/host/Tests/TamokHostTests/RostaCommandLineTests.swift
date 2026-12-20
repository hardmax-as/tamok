#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
@testable import TamokHost
import Testing

/// Captures stdout/stderr and feeds deterministic stdin for in-process `RostaCommandLine` tests.
final class TestRostaIO: Sendable {
  private let stdinData: Data
  private let isTTY: Bool
  private let stdoutBox = Mutex(Data())
  private let stderrBox = Mutex<[String]>([])

  init(stdin: Data = Data(), isTTY: Bool = true) {
    stdinData = stdin
    self.isTTY = isTTY
  }

  var io: RostaIO {
    RostaIO(
      readStdin: { maxBytes in
        guard self.stdinData.count <= maxBytes else {
          throw RostaError("Standard input exceeds \(maxBytes)-byte limit.")
        }
        return self.stdinData
      },
      writeStdout: { data in
        self.stdoutBox.withLock { buffer in buffer.append(data) }
      },
      writeStderr: { line in
        self.stderrBox.withLock { lines in lines.append(line) }
      },
      isStdinTTY: { self.isTTY }
    )
  }

  var stdoutData: Data {
    stdoutBox.withLock { buffer in buffer }
  }

  var stdout: String {
    String(bytes: stdoutData, encoding: .utf8) ?? ""
  }

  var stderr: String {
    stderrBox.withLock { lines in lines.joined(separator: "\n") }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct RostaCommandLineTests {
  @Test(arguments: [
    [],
    ["bogus"],
    ["ls", "extra"],
    ["ls", "--short", "--json"],
    ["new"],
    ["new", "s1", "--cwd"],
    ["attach"],
    ["history"],
    ["history", "s1", "--vt", "--html"],
    ["history", "s1", "--scrollback", "-1"],
    ["send"],
    ["run"],
    ["run", "s1"],
    ["wait"],
    ["tail"],
    ["print"],
    ["write", "s1"],
    ["detach"],
    ["kill"],
    ["get"],
    ["set", "s1"],
    ["clear"],
    ["print-env"],
    ["completions"],
  ])
  func refusesMalformedCommandsWithUsageExit64(_ arguments: [String]) async {
    let capture = TestRostaIO()
    #expect(await RostaCommandLine.run(arguments, environment: [:], executable: nil, io: capture.io) == 64)
    #expect(!capture.stderr.isEmpty)
  }

  @Test func helpVersionAndCompletionsSucceed() async {
    for arg in ["--help", "-h", "help"] {
      let capture = TestRostaIO()
      #expect(await RostaCommandLine.run([arg], environment: [:], executable: nil, io: capture.io) == 0)
      #expect(capture.stdout.contains("rosta <command>"))
    }
    let demoDir = "/tmp/rosta-demo-version"
    let expectedDir = RostaCreate.canonicalParentPath(for: demoDir)
    for arg in ["version", "v", "--version"] {
      let capture = TestRostaIO()
      let code = await RostaCommandLine.run(
        [arg], environment: ["TAMOK_KEEPER_DIRECTORY": demoDir], executable: nil, io: capture.io
      )
      #expect(code == 0)
      #expect(capture.stdout.contains("rosta "))
      #expect(capture.stdout.contains("sessions_dir\t\(expectedDir)"))
    }
    for (shell, marker) in [
      ("bash", "_rosta_completions"),
      ("zsh", "#compdef rosta"),
      ("fish", "complete -c rosta"),
    ] {
      let capture = TestRostaIO()
      #expect(await RostaCommandLine
        .run(["completions", shell], environment: [:], executable: nil, io: capture.io) == 0)
      #expect(capture.stdout.contains(marker))
      #expect(capture.stdout.contains("rosta ls --short"))
    }
    let badShell = TestRostaIO()
    #expect(await RostaCommandLine.run(["c", "powershell"], environment: [:], executable: nil, io: badShell.io) == 1)
  }

  @Test func parsesAllAliasesAndFlexibleFlagOrdering() throws {
    #expect(try RostaCommandLine.parse(["list", "--short"]) == .list(short: true, json: false))
    #expect(try RostaCommandLine.parse(["l", "--json"]) == .list(short: false, json: true))

    // History flags work both before and after `<name>`.
    let expectedHistory = RostaCommandLine.ParsedCommand.history(
      name: "demo",
      options: RostaHistoryOptions(screenOnly: true, scrollbackLines: 40, format: .html)
    )
    #expect(try RostaCommandLine
      .parse(["history", "demo", "--screen", "--scrollback", "40", "--html"]) == expectedHistory)
    #expect(try RostaCommandLine.parse(["hi", "--screen", "--scrollback=40", "--html", "demo"]) == expectedHistory)

    // `new` and `attach` options with command after `--` or positional.
    let parsedNew = try RostaCommandLine.parse([
      "new", "worker-1", "--cwd", "/tmp", "--labels", "role=dev team=core", "--shell", "/bin/zsh", "--", "echo", "hi",
    ])
    #expect(parsedNew == .new(RostaCreate.Options(
      name: "worker-1", cwd: "/tmp", labels: [("role", "dev"), ("team", "core")], shell: "/bin/zsh", command: [
        "echo",
        "hi",
      ]
    )))
    let parsedAttach = try RostaCommandLine.parse(["a", "--cwd=/tmp", "worker-1", "zsh"])
    #expect(parsedAttach == .attach(RostaCreate.Options(
      name: "worker-1", cwd: "/tmp", labels: [], shell: nil, command: ["zsh"]
    )))

    #expect(try RostaCommandLine.parse(["s", "demo", "hello", "world"]) == .send(
      name: "demo",
      textArgs: ["hello", "world"]
    ))
    #expect(try RostaCommandLine.parse(["p", "demo", "notice"]) == .displayPrint(name: "demo", textArgs: ["notice"]))
    #expect(try RostaCommandLine.parse(["r", "demo", "-d", "echo", "ok"]) == .runCmd(
      name: "demo", detach: true, forceStdin: false, command: ["echo", "ok"]
    ))
    #expect(try RostaCommandLine.parse(["r", "--detach", "demo", "--", "ls", "-la"]) == .runCmd(
      name: "demo", detach: true, forceStdin: false, command: ["ls", "-la"]
    ))
    #expect(try RostaCommandLine.parse(["w", "a", "b"]) == .wait(names: ["a", "b"]))
    #expect(try RostaCommandLine.parse(["t", "a", "b"]) == .tail(names: ["a", "b"]))
    #expect(try RostaCommandLine.parse(["wr", "demo", "out.txt"]) == .write(name: "demo", filePath: "out.txt"))
    #expect(try RostaCommandLine.parse(["d", "demo"]) == .detach(name: "demo"))
    #expect(try RostaCommandLine.parse(["k", "a", "--force", "b"]) == .kill(names: ["a", "b"], force: true))
    #expect(try RostaCommandLine.parse(["print-env", "-s", "demo", "PWD"]) == .printEnv(
      name: "demo", key: "PWD", shellQuote: true
    ))
    #expect(try RostaCommandLine.parse(["print-env", "demo", "--shell"]) == .printEnv(
      name: "demo", key: nil, shellQuote: true
    ))
  }

  @Test func validatesSessionNamesAndDotResolution() throws {
    for good in ["a", "worker-1", "my.app_2", "R0_9.test"] {
      #expect(RostaMetadata.isValidSessionName(good))
    }
    for bad in ["", ".", "..", ".hidden", "a..b", "a/b", "-lead", "space name", String(repeating: "a", count: 49)] {
      #expect(!RostaMetadata.isValidSessionName(bad))
    }
    #expect(try RostaMetadata.resolveSessionName(".", environment: ["ROSTA_SESSION": "my-sess"]) == "my-sess")
    #expect(try RostaMetadata.resolveSessionName(".", environment: ["TAMOK_ROSTA_SESSION": "alt-sess"]) == "alt-sess")
    #expect(throws: RostaError.self) {
      _ = try RostaMetadata.resolveSessionName(".", environment: [:])
    }
    let hugeRoot = "/" + String(repeating: "x", count: 200)
    #expect(!RostaMetadata.fitsUnixSocketPath(sessionsDirectory: hugeRoot, name: "demo"))
    #expect(RostaMetadata.fitsUnixSocketPath(sessionsDirectory: "/tmp/r", name: "demo"))
  }

  @Test func stripsANSIAndEscapesHTMLSafely() {
    let vt = Data("\u{1B}[32mHello\u{1B}[0m \u{1B}]0;title\u{07}<script>&\"'world\r\n".utf8)
    let plain = RostaText.stripANSI(vt)
    #expect(plain == "Hello <script>&\"'world\n")
    let html = RostaText.wrapHTML(plain)
    #expect(html == "<pre class=\"rosta-history\">Hello &lt;script&gt;&amp;&quot;&#39;world\n</pre>\n")
    #expect(!html.contains("<script>"))
  }

  @Test func stripANSIExpandsGhosttyCursorForwardBlankCellsToSpaces() {
    let raw = "\u{1B}[?25l\u{1B}[1CDo\u{1B}[1Cyou\u{1B}[1Cwant\u{1B}[1Cto\u{1B}[1Cproceed?\r\n"
      + "from\u{1B}[1Cthe\u{1B}[1Cagent\u{1B}[39Cctrl+x\u{1B}[Cdone\r\n"
    let plain = RostaText.stripANSI(Data(raw.utf8))
    #expect(plain.hasPrefix(" Do you want to proceed?\n"))
    #expect(plain.contains("from the agent"))
    #expect(plain.contains("ctrl+x done\n"))
  }

  @Test func labelStorageEnforcesLimitsPermissionsAndUnset() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rosta-lbl-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: dir,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: dir) }
    guard let canonical = RostaCreate.realpathString(dir.path) else {
      Issue.record("Failed to resolve temp directory"); return
    }

    let initial = try RostaMetadata.applyLabels([("a", "1"), ("b", "hello world")], to: [:])
    try RostaMetadata.saveLabels(initial, in: canonical)
    #expect(RostaMetadata.loadLabels(in: canonical) == ["a": "1", "b": "hello world"])

    var info = stat()
    try #require(lstat(canonical + "/labels.json", &info) == 0)
    #expect((info.st_mode & 0o777) == 0o600)

    let afterUnset = try RostaMetadata.applyLabels([("a", "")], to: initial)
    try RostaMetadata.saveLabels(afterUnset, in: canonical)
    #expect(RostaMetadata.loadLabels(in: canonical) == ["b": "hello world"])

    // Max 64 keys enforced.
    let tooMany = (0 ..< 65).map { ("k\($0)", "v") }
    #expect(throws: RostaError.self) {
      _ = try RostaMetadata.applyLabels(tooMany, to: [:])
    }
    #expect(throws: RostaError.self) {
      _ = try RostaMetadata.parseLabelAssignments(["bad=line\nbreak"])
    }
    #expect(RostaMetadata.shellSingleQuote("it's ok") == "'it'\\''s ok'")
  }

  @Test func writeTargetRejectsTraversalAndResolvesCommandsOnPath() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rosta-wr-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let canonical = try #require(RostaCreate.realpathString(dir.path))

    let okTarget = try RostaRunAndFiles.resolveWriteTarget(filePath: "sub.txt", canonicalCwd: canonical)
    #expect(okTarget.path == canonical + "/sub.txt")
    #expect(throws: RostaError.self) {
      _ = try RostaRunAndFiles.resolveWriteTarget(filePath: "../escape.txt", canonicalCwd: canonical)
    }

    let resolved = try RostaCreate.resolveCommand(["sh", "-c", "true"], cwd: canonical, pathEnv: "/bin:/usr/bin")
    #expect(resolved[0].hasPrefix("/"))
    #expect(resolved.dropFirst() == ["-c", "true"])
  }
}
