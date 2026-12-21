import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Paired production host against a Zig keeper built with the disposable status-steps fixture.
@Suite(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_KEEPER"] != nil))
struct KeeperPairedTests {
  @Test func detachedSnapshotLiveUpdatesClearAndHostReattach() async throws {
    let env = ProcessInfo.processInfo.environment
    try await exerciseStatus(binary: #require(env["TAMOK_TEST_KEEPER"]), supportsScreen: true)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_LEGACY_KEEPER"] != nil))
  func olderKeeperRetainsStatusThroughPairedHost() async throws {
    let env = ProcessInfo.processInfo.environment
    try await exerciseStatus(binary: #require(env["TAMOK_TEST_LEGACY_KEEPER"]), supportsScreen: false)
  }

  private func exerciseStatus(binary: String, supportsScreen: Bool) async throws {
    let env = ProcessInfo.processInfo.environment
    let host = try #require(env["TAMOK_TEST_HOST"])
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = root.appending(path: "keepers")
    let sessionDir = dir.appending(path: "demo")
    try FileManager.default.createDirectory(
      at: sessionDir,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let fifo = sessionDir.appending(path: "status-steps")
    try #require(mkfifo(fifo.path, 0o600) == 0)
    let keeper = Process()
    keeper.executableURL = URL(fileURLWithPath: binary)
    keeper.currentDirectoryURL = sessionDir
    try keeper.run()
    defer { stopFixture(keeper) }
    try await eventually(timeout: .seconds(10)) {
      (try? String(contentsOf: sessionDir.appending(path: "status-phase"), encoding: .utf8)) == "blocked\n"
    }
    let fd = open(fifo.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
    try #require(fd >= 0)
    let steps = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    let data = root.appending(path: "data")
    try SecureFile.ensureDirectory(data)
    let (device, id) = try await firstAttachment(host: host, dir: dir, data: data, supportsScreen: supportsScreen)
    // The same child writes its next report while both the paired viewer and the host are gone.
    try steps.write(contentsOf: Data("working\n".utf8))
    try await eventually {
      (try? String(contentsOf: sessionDir.appending(path: "status-phase"), encoding: .utf8)) == "working\n"
    }
    let second = try await FixtureHost.start(host, directory: dir, data: data)
    defer { stopFixture(second.process) }
    let next = try await second.connect(device)
    defer { next.close() }
    let working = try await session(next, state: .working)
    #expect(working.id == id && working.agent == "fixture")
    #expect(working.capabilities == (supportsScreen ? [.readScreen, .readTerminalHistory, .park] : [.park]))
    try await next.send(.subscribe(sessionId: working.id, transcript: false, screen: true))
    try steps.write(contentsOf: Data("clear\n".utf8))
    let cleared = try await session(next, state: .unknown, deltaOnly: true)
    #expect(cleared.preview == nil && cleared.pendingPermission == nil && cleared.inboxRow == nil)
    try steps.write(contentsOf: Data("working\n".utf8))
    _ = try await session(next, state: .working, deltaOnly: true)
    try steps.write(contentsOf: Data("exit\n".utf8))
    _ = try await next.receive { frame -> Bool? in
      guard case .sessionRemoved(_, "keeper:demo") = frame else { return nil }
      return true
    }
    try await eventually { !keeper.isRunning }
  }

  @Test func pairedScreenAfterLastDetachPreservesLocalShellControl() async throws {
    let env = ProcessInfo.processInfo.environment
    let keeper = Process()
    keeper.executableURL = try URL(fileURLWithPath: #require(env["TAMOK_TEST_KEEPER"]))
    let host = try #require(env["TAMOK_TEST_HOST"])
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = root.appending(path: "keepers")
    let shell = dir.appending(path: "demo")
    try SecureFile.ensureDirectory(dir)
    try SecureFile.ensureDirectory(shell)
    keeper.currentDirectoryURL = shell
    keeper.arguments = ["--shell"]
    try keeper.run()
    defer { stopFixture(keeper) }
    let socket = shell.appending(path: "keeper.v1")
    try await prepareAndDetachShell(in: shell, socket: socket)

    let data = root.appending(path: "data")
    try SecureFile.ensureDirectory(data)
    let (code, _) = try await DeviceStore(directory: data).createPairingCode()
    let (replacement, returning) = try await readAcrossHostReplacement(
      host: host, directory: dir, data: data, code: code, keeper: keeper.processIdentifier
    )
    defer { stopFixture(replacement.process) }
    defer { returning.close() }
    try await returning.send(.subscribe(sessionId: "keeper:demo", transcript: false, screen: true))
    let detached = try await returning.receive { $0.screenSnapshot }
    #expect(detached.sessionId == "keeper:demo" && detached.columns == 87 && detached.rows == 26)
    #expect(detached.vt.contains("shell-\(keeper.processIdentifier)") && !detached.vt.contains("history-only"))

    let controller = try keeperController(socket, columns: 91, rows: 27)
    defer { try? controller.close() }
    let attached = try await returning.receive { $0.screenSnapshot }
    #expect(attached.sessionId == "keeper:demo" && attached.columns == 91 && attached.rows == 27)
    #expect(attached.vt.contains("shell-\(keeper.processIdentifier)"))
    try typeFixtureLine("controller-only", into: controller)
    let size = shell.appending(path: "size")
    try await eventually { (try? String(contentsOf: size, encoding: .utf8)) == "27 91\n" }
    #expect(try String(contentsOf: shell.appending(path: "input"), encoding: .utf8) == "controller-only\n")
    try typeFixtureLine("exit", into: controller)
    try await eventually { !keeper.isRunning }
  }

  private func prepareAndDetachShell(in shell: URL, socket: URL) async throws {
    try await eventually { UnixSocket.isListening(socket.path) }
    let first = try keeperController(socket, columns: 87, rows: 26)
    try await eventually {
      var bytes = [UInt8](repeating: 0, count: 4096)
      let count = recv(first.fileDescriptor, &bytes, bytes.count, Int32(MSG_PEEK | MSG_DONTWAIT))
      return count > 0 && Data(bytes.prefix(count)).range(of: Data("rosta$".utf8)) != nil
    }
    // Disable echo, scroll the initial command into history and block on one literal input line.
    try typeFixtureLine(
      #"stty -echo; echo history-only; for i in {1..400}; do echo history-row-$i; done; "# +
        #"echo "shell-$PPID"; touch ready; "# +
        #"IFS= read -r line; printf '%s\n' "$line" > input; stty size > size"#, into: first
    )
    try await eventually { FileManager.default.fileExists(atPath: shell.appending(path: "ready").path) }
    try first.close()
  }

  private func firstAttachment(
    host: String,
    dir: URL,
    data: URL,
    supportsScreen: Bool
  ) async throws -> (PairResponse, String) {
    let (code, _) = try await DeviceStore(directory: data).createPairingCode()
    let first = try await FixtureHost.start(host, directory: dir, data: data)
    defer { stopFixture(first.process) }
    let device = try await first.pair(code: code)
    let client = try await first.connect(device)
    defer { client.close() }
    let blocked = try await session(client, state: .needsYou(reason: .permission))
    #expect(blocked.preview == "Gjennomgå 東京 👩🏽‍💻" && blocked.agent == "fixture")
    #expect(blocked.capabilities == (supportsScreen ? [.readScreen, .readTerminalHistory, .park] : [.park]))
    try await client.send(.sendText(requestId: "refusal", sessionId: blocked.id, text: "unused"))
    let refused = try await client.receive { frame -> Bool? in
      guard case let .writeResult("refusal", error) = frame else { return nil }
      return error != nil
    }
    #expect(refused)
    return (device, blocked.id)
  }

  func session(
    _ client: WSClient,
    state: SessionState,
    source: StatusSource = .programStatus,
    deltaOnly: Bool = false
  ) async throws -> SessionSummary {
    try await client.receive { frame in
      let rows: [SessionSummary]
      switch frame {
      case let .snapshot(_, sessions) where !deltaOnly: rows = sessions
      case let .sessionUpdated(_, row): rows = [row]
      default: return nil
      }
      return rows.first { $0.id == "keeper:demo" && $0.state == state && $0.statusSource == source }
    }
  }
}

func stopFixture(_ process: Process) {
  guard process.isRunning else { return }
  process.terminate()
  // Foundation's waitUntilExit() can remain in a run loop after the child has been reaped.
  let deadline = ContinuousClock.now + .seconds(5)
  while process.isRunning {
    if kill(process.processIdentifier, 0) == -1, errno == ESRCH {
      return
    }
    guard ContinuousClock.now < deadline else {
      Issue.record("Disposable fixture did not terminate within five seconds")
      return
    }
    Thread.sleep(forTimeInterval: 0.02)
  }
}

struct FixtureHost {
  let process: Process
  let port: Int

  static func start(
    _ binary: String,
    directory: URL,
    data: URL,
    managedSend: Bool = false,
    sizeDevices: [String] = []
  ) async throws -> Self {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = ["serve", "--port", "0"]
    process.environment = [
      "TAMOK_DATA_DIR": data.path,
      "TAMOK_KEEPER_ONLY_DIRECTORY": directory.path,
      "TAMOK_FIXTURE_PREVIEW_KEYCHAIN": data.appending(path: "unavailable.keychain").path,
      "PATH": "/usr/bin:/bin",
      "LOG_LEVEL": "critical",
    ]
    process.environment?["TAMOK_KEEPER_SIZE_DEVICES"] = sizeDevices.joined(separator: ",")
    if managedSend {
      process.environment?["TAMOK_KEEPER_MANAGED_SEND"] = "1"
    }
    let log = data.appending(path: UUID().uuidString)
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let output = try FileHandle(forWritingTo: log)
    defer { try? output.close() }
    process.standardError = output
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    do {
      let portPattern = /listening on http:\/\/127\.0\.0\.1:(\d+)/
      let deadline = ContinuousClock.now + .seconds(10)
      while process.isRunning, ContinuousClock.now < deadline {
        let text = try String(contentsOf: log, encoding: .utf8)
        if let match = text.firstMatch(of: portPattern), let port = Int(match.1) {
          return FixtureHost(process: process, port: port)
        }
        try await Task.sleep(for: .milliseconds(25))
      }
      throw TimeoutError()
    } catch {
      stopFixture(process)
      throw error
    }
  }

  func pair(code: String) async throws -> PairResponse {
    var request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:\(port)/v1/pair")))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try WireCoding.wireEncoder().encode(PairRequest(code: code, deviceName: "Keeper test"))
    let (data, response) = try await URLSession.shared.data(for: request)
    try #require((response as? HTTPURLResponse)?.statusCode == 200)
    return try WireCoding.decoder().decode(PairResponse.self, from: data)
  }

  func connect(_ device: PairResponse, size: Bool = false) async throws -> WSClient {
    var request = try URLRequest(url: #require(URL(string: "ws://127.0.0.1:\(port)/v1/ws")))
    request.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
    let client = WSClient(request: request)
    var hello = Hello(deviceId: device.deviceId, lastSeq: nil)
    hello.wantsSizeControl = size ? true : nil
    try await client.send(.hello(hello))
    return client
  }
}

extension KeeperPairedTests {
  /// The native driver owns the local controller. This client observes through the paired host.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_RECOVERY_DRIVER"] != nil))
  func seededShellRecovery() async throws {
    let env = ProcessInfo.processInfo.environment
    let driver = try #require(env["TAMOK_RECOVERY_DRIVER"])
    let host = try #require(env["TAMOK_TEST_HOST"])
    let seeds = try #require(env["TAMOK_RECOVERY_SEEDS"]).split(separator: " ")
    for value in seeds {
      let seed = try #require(UInt32(value))
      let start = ContinuousClock.now
      do {
        try await recovery(seed: seed, driver: driver, host: host)
        print("paired recovery seed=\(seed) elapsed=\(start.duration(to: .now))")
      } catch {
        let invariant = (error as? RecoveryFailure)?.invariant ?? "paired fixture lifecycle"
        let replay = "prototypes/keeper-m0/recovery.sh \(seed)"
        Issue.record("FAIL seed=\(seed) invariant=\(invariant) replay=\(replay)")
        return
      }
    }
  }

  private func recovery(seed: UInt32, driver: String, host: String) async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let keepers = root.appending(path: "keepers")
    let data = root.appending(path: "data")
    try SecureFile.ensureDirectory(keepers)
    try SecureFile.ensureDirectory(data)
    let worker = Process()
    worker.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    worker.arguments = [driver, String(seed)]
    worker.currentDirectoryURL = root
    try worker.run()
    defer { stopFixture(worker) }
    let exchange = RecoveryExchange(root: root, worker: worker)

    let before = try await exchange.marker("before")
    let (code, _) = try await DeviceStore(directory: data).createPairingCode()
    let first = try await FixtureHost.start(host, directory: keepers, data: data)
    defer { stopFixture(first.process) }
    let device = try await first.pair(code: code)
    let initial = try await observe(first, device: device)
    defer { initial.close() }
    try await exchange.capture(before, from: initial, phase: "before")
    try await exchange.capture(exchange.marker("stop"), from: initial, phase: "stop") {
      initial.close()
      stopFixture(first.process)
      guard !first.process.isRunning else { throw RecoveryFailure("first host exited") }
    }

    let restart = try await exchange.marker("restart")
    let replacement = try await FixtureHost.start(host, directory: keepers, data: data)
    defer { stopFixture(replacement.process) }
    let returning = try await observe(replacement, device: device)
    defer { returning.close() }
    try await exchange.capture(restart, from: returning, phase: "restart")
    try await exchange.capture(exchange.marker("live"), from: returning, phase: "live")
    try await eventually(timeout: .seconds(10)) { !worker.isRunning }
    guard worker.terminationStatus == 0 else { throw RecoveryFailure("native checks completed") }
  }

  private func observe(_ host: FixtureHost, device: PairResponse) async throws -> WSClient {
    let client = try await host.connect(device)
    do {
      let row = try await session(client, state: .idle, source: .heuristic)
      guard row.capabilities == [.readScreen, .readTerminalHistory, .park]
      else { throw RecoveryFailure("read-only capabilities") }
      try await client.send(.sendText(requestId: "refusal", sessionId: row.id, text: "unused"))
      let refused = try await client.receive { $0.writeResult("refusal") }
      guard refused?.code == .notSupported else { throw RecoveryFailure("paired write refused") }
      try await client.send(.subscribe(sessionId: row.id, transcript: false, screen: true))
      return client
    } catch {
      client.close()
      throw error
    }
  }
}

private struct RecoveryFailure: Error {
  let invariant: String

  init(_ invariant: String) {
    self.invariant = invariant
  }
}

struct RecoveryExchange {
  let root: URL
  let worker: Process

  func marker(_ phase: String) async throws -> String {
    let request = root.appending(path: phase)
    do {
      try await eventually(timeout: .seconds(20)) {
        guard worker.isRunning else { throw TimeoutError() }
        return FileManager.default.fileExists(atPath: request.path)
      }
      return try String(contentsOf: request, encoding: .utf8)
    } catch {
      throw RecoveryFailure("native checkpoint \(phase)")
    }
  }

  func capture(
    _ marker: String,
    from client: WSClient,
    phase: String,
    beforeRelease: () throws -> Void = {}
  ) async throws {
    let screen: ScreenSnapshot
    do {
      screen = try await client.receive { frame in
        guard let screen = frame.screenSnapshot, screen.vt.contains(marker) else { return nil }
        return screen
      }
    } catch {
      throw RecoveryFailure("paired preview reached \(phase)")
    }
    try beforeRelease()
    try WireCoding.wireEncoder().encode(screen).write(to: root.appending(path: phase + ".json"), options: .atomic)
  }
}
