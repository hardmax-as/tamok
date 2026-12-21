import Foundation
@testable import TamokHost
import Testing

/// The real Kimi Code program against a scripted model on loopback (`Fixtures/kimi-model.py`): no account, no login and
/// no real model. It runs on throwaway tmux and rosta terminals, and the host only knows those. Needs an npm install of
/// `@moonshot-ai/kimi-code` somewhere (`npm install --prefix <dir> --ignore-scripts`):
///   KIMI_CODE_HOME=/tmp/kimi-it TAMOK_KIMI_IT=<dir>/node_modules/.bin/kimi TAMOK_TEST_KEEPER=<rosta> \
///     swift test --filter KimiLiveTests
/// `KIMI_CODE_HOME` must not exist yet: each test makes it and deletes it.
enum KimiLive {
  static let environment = ProcessInfo.processInfo.environment
  static let wanted = environment["TAMOK_KIMI_IT"] != nil && environment["KIMI_CODE_HOME"]?
    .hasPrefix("/") == true && ExecutableLocator.find("tmux") != nil

  /// One throwaway folder with the model, Kimi's settings and a project to work in.
  final class World {
    let dir: String
    let work: String
    let home: String
    private let model = Process()

    init() throws {
      dir = try RealTerminal.scratch("kimi")
      work = try #require(FileAccessPolicy.realPath(dir)) + "/shop"
      home = try #require(environment["KIMI_CODE_HOME"])
      // Never someone's real folder: it must not exist yet.
      try #require(!FileManager.default.fileExists(atPath: home), "KIMI_CODE_HOME must be a new folder")
      for folder in [work, home, dir + "/home"] {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      }
      let output = Pipe()
      model.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
      model.arguments = ["-I", Fixture.url("kimi-model.py").path]
      model.standardOutput = output
      try model.run()
      let line = try #require(String(data: output.fileHandleForReading.availableData, encoding: .utf8))
      let port = try #require(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))
      try """
      default_model = "fixture/fixture-model"
      default_permission_mode = "manual"
      telemetry = false
      [providers.fixture]
      type = "openai"
      base_url = "http://127.0.0.1:\(port)/v1"
      api_key = "not-a-real-key"
      [models."fixture/fixture-model"]
      provider = "fixture"
      model = "fixture-model"
      max_context_size = 100000
      capabilities = ["tool_use"]
      """.write(toFile: home + "/config.toml", atomically: true, encoding: .utf8)
    }

    func stop() {
      // `waitUntilExit` can hang on a test's thread, and nothing here needs the model gone.
      model.terminate()
      try? FileManager.default.removeItem(atPath: dir)
      try? FileManager.default.removeItem(atPath: home)
    }

    /// Kimi's own settings turn off telemetry and updates; the dead proxy stops everything else that is not loopback.
    func command(_ arguments: String = "") throws -> String {
      let proxy = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].map { "\($0)=http://127.0.0.1:9" }
      let settings = [
        "HOME=\(dir)/home", "KIMI_CODE_HOME=\(home)", "KIMI_DISABLE_TELEMETRY=1", "KIMI_CODE_NO_AUTO_UPDATE=1",
        "KIMI_CODE_REGION_MARKER=off", "KIMI_CODE_TRUST_WORKSPACE=1", "PATH=\(environment["PATH"] ?? "")",
      ]
      let program = try [#require(environment["TAMOK_KIMI_IT"]), arguments]
      // A script, because a line typed at a terminal holds no more than 1024 bytes.
      let script = dir + "/" + UUID().uuidString.prefix(8) + ".sh"
      let line = (settings + proxy).map { "export '\($0)'\n" }.joined() + "exec " + program.joined(separator: " ")
      try "cd \(work)\n\(line)\n".write(toFile: script, atomically: true, encoding: .utf8)
      return "exec sh " + script
    }

    func enrichers() -> (claude: ClaudeCodeEnricher, codex: CodexEnricher) {
      RealTerminal.emptyEnrichers(dir: dir, runner: ProcessCommandRunner())
    }
  }

  /// A place to run a program and type at it, as the user does. Not the phone's way in.
  protocol Terminal {
    func open(_ name: String, _ command: String) async throws
    func type(_ text: String, in name: String) async throws
    func escape(in name: String) async throws
    func source(_ world: World) -> any SessionSource
    func close() async
  }

  struct Tmux: Terminal {
    let path: String
    let socket: String

    func run(_ arguments: String...) async throws {
      let result = try await RealTerminal.run(path, ["-S", socket, "-f", "/dev/null"] + arguments)
      #expect(result.status == 0)
    }

    func open(_ name: String, _ command: String) async throws {
      try await run("new-session", "-d", "-s", name, "-x", "100", "-y", "40", command)
    }

    func type(_ text: String, in name: String) async throws {
      try await run("send-keys", "-t", name, "-l", text)
      try await Task.sleep(for: .milliseconds(500))
      try await run("send-keys", "-t", name, "Enter")
    }

    func key(_ key: String, in name: String) async throws {
      try await run("send-keys", "-t", name, key)
    }

    func escape(in name: String) async throws {
      try await key("Escape", in: name)
    }

    func source(_ world: World) -> any SessionSource {
      let runner = ProcessCommandRunner()
      let (claude, codex) = world.enrichers()
      return TmuxSource(
        configuration: .init(
          tmuxPath: path, sockets: { [socket] in [socket] }, programStatus: TmuxControlFollower(tmuxPath: path)
        ),
        runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
      )
    }

    func close() async {
      _ = try? await RealTerminal.run(path, ["-S", socket, "kill-server"])
    }
  }

  /// One keeper per name, each with a shell and an attached terminal.
  final class Rosta: Terminal {
    private let binary: String
    private let directory: URL
    private var keepers: [Process] = []
    private var controllers: [String: FileHandle] = [:]

    init(_ world: World) throws {
      binary = try #require(environment["TAMOK_TEST_KEEPER"])
      directory = try URL(fileURLWithPath: #require(FileAccessPolicy.realPath(world.dir))).appending(path: "r")
      try SecureFile.ensureDirectory(directory)
    }

    func open(_ name: String, _ command: String) async throws {
      let shell = directory.appending(path: name)
      try SecureFile.ensureDirectory(shell)
      let keeper = Process()
      keeper.executableURL = URL(fileURLWithPath: binary)
      keeper.currentDirectoryURL = shell
      keeper.arguments = ["--shell"]
      keeper.standardError = FileHandle.nullDevice
      try keeper.run()
      keepers.append(keeper)
      let socket = shell.appending(path: "keeper.v1")
      try await eventually { UnixSocket.isListening(socket.path) }
      let controller = try keeperController(socket, columns: 100, rows: 40)
      // An attached terminal keeps reading; one that does not is dropped by the keeper.
      controller.readabilityHandler = { _ = $0.availableData }
      controllers[name] = controller
      try await type(command, in: name)
    }

    func press(_ text: String, in name: String) async throws {
      let controller = try #require(controllers[name])
      try controller.write(contentsOf: Data(text.utf8.flatMap { [1, 0x49, $0, 0] }))
      try await Task.sleep(for: .milliseconds(500))
    }

    func type(_ text: String, in name: String) async throws {
      try await press(text, in: name)
      try await press("\r", in: name)
    }

    func escape(in name: String) async throws {
      try await press("\u{1B}", in: name)
      try await Task.sleep(for: .milliseconds(500))
    }

    func source(_ world: World) -> any SessionSource {
      let (claude, codex) = world.enrichers()
      let runner = ProcessCommandRunner()
      return KeeperSource(path: directory.path, identity: KeeperIdentity(
        runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
      ))
    }

    func close() async {
      for controller in controllers.values {
        controller.readabilityHandler = nil
        try? controller.close()
      }
      keepers.forEach(stopFixture)
    }
  }
}
