import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Keys, Paste and Stop from a phone to a keeper session (TAM-144): only through the keeper's keyboard grant, for the
/// shell instance the phone showed, and only from a device the host lets use terminals.
@Suite(.timeLimit(.minutes(5)), .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
struct KeeperKeyboardTests {
  @Test func keysPasteAndStopTextReachTheShellThePhoneShowed() async throws {
    let keeper = try await FakeKeyboardKeeper()
    defer { keeper.close() }
    let registry = SessionRegistry(refreshInterval: .seconds(60), startSeq: 1000)
    await registry.register(keeper.source)
    await registry.start()
    defer { Task { await registry.stop() } }
    let row = try #require(await registry.session("keeper:build"))
    #expect(row.capabilities.contains(.sendKeys))
    let shell = try #require(row.terminalInstance)

    try await registry.send(key: .escape, sessionID: row.id, instance: shell)
    try await registry.paste(text: "make", sessionID: row.id, instance: shell)
    try await registry.send(text: "stop", sessionID: row.id, instance: shell)
    try await eventually(timeout: .seconds(30)) {
      keeper.typed() == "\u{1B}" + "\u{1B}[200~make\u{1B}[201~" + "\u{1B}[200~stop\u{1B}[201~\r"
    }
    // Another shell than the current one, or none: refused before any byte.
    let before = keeper.typed()
    await #expect(throws: SourceError.stalePrompt) {
      try await registry.send(key: .ctrlC, sessionID: row.id, instance: UUID())
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await registry.paste(text: "x", sessionID: row.id, instance: nil)
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(keeper.typed() == before)
  }

  /// The device grant is the host's `TAMOK_TERMINAL_DEVICES`, the one the Mac's interactive terminal needs.
  @Test func aDeviceWithoutTheTerminalGrantCannotTypeIntoAKeeperSession() async throws {
    let keeper = try await FakeKeyboardKeeper()
    defer { keeper.close() }
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.runtime.register([keeper.source])
    let row = try await eventuallyValue { await host.runtime.server.registry.session("keeper:build") }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.send(.hello(Hello(deviceId: device.deviceId, lastSeq: nil)))
    try await client.send(.sendKey(
      requestId: "k-1", sessionId: row.id, key: .escape, terminalInstance: row.terminalInstance
    ))
    let error = try await client.receive(timeout: .seconds(30)) { frame -> WireError?? in
      if case let .writeResult("k-1", error) = frame {
        return .some(error)
      }
      return nil
    }
    #expect(error == ClientConnection.noKeyboardGrant)
    try await client.send(.broadcastText(requestId: "broadcast", sessionId: row.id, revision: UUID(), text: "Status?"))
    #expect(try await client.receive { $0.writeResult("broadcast") } == .some(ClientConnection.noKeyboardGrant))
    try await client.send(.interruptAndSend(
      requestId: "stop", sessionId: row.id, text: "Once", terminalInstance: row.terminalInstance
    ))
    try await client.send(.readSendReceipt(requestId: "check-stop", originalId: "stop"))
    let receipt = try #require(try await client.receive { $0.writeResult("check-stop") })
    #expect(receipt.noSessionInput == true && receipt.message == ClientConnection.noKeyboardGrant.message)
    try await Task.sleep(for: .milliseconds(300))
    #expect(keeper.typed().isEmpty)
  }

  private func eventuallyValue<T: Sendable>(_ read: @Sendable () async -> T?) async throws -> T {
    let deadline = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < deadline {
      if let value = await read() {
        return value
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw TimeoutError()
  }
}

/// A keeper that offers keyboard input, played by a small Python process. It listens from inside the session's
/// folder, so the host trusts it as that folder's keeper, and it writes every input frame's bytes to a file.
struct FakeKeyboardKeeper {
  let root: URL
  let source: KeeperSource
  let process: Process
  let output: URL
  let follower: Task<Void, Never>

  static let script = """
  import os, socket, sys, threading, time
  directory, output, state = sys.argv[1:]
  os.chdir(directory)
  server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
  server.bind("keeper.v1")
  os.chmod("keeper.v1", 0o600)  # The host only talks to a private socket.
  server.listen(8)
  open(output + ".ready", "w").close()
  watches = []
  def serve(connection):
      header = connection.recv(4)
      if len(header) == 4 and header[1] == 0x57:
          # W 1 3 asks for keys, W 1 4 for keys with change notices.
          offer = b"managed-keys-notify-v1" if header[3] == 4 else b"managed-keys-v1"
          connection.sendall(offer + b"\\n" + state.encode() + b"\\t\\t\\tclaude\\tBuild\\tCompiling\\n")
          watches.append(connection)
          if state == "idle":
              while not os.path.exists(output + ".prompt"):
                  time.sleep(0.01)
              connection.sendall(b"idle\\t\\t\\tclaude\\tBuild\\t\\n")
          return
      if len(header) == 4 and header[1] == 0x53:
          connection.sendall(bytes([1, 0x53, 80, 24, 0, 0, 0, 1]) + b">")
          connection.close()
          return
      if len(header) == 4 and header[1] == 0x50:
          proof = bytes([1, 0x50, 1, 0, 0, 0, 0, 1]) if os.path.exists(output + ".prompt") else bytes(8)
          connection.sendall(proof)
          connection.close()
          return
      if len(header) == 4 and header[1] == 0x4A:
          connection.sendall(bytes([1, 0x47, 0, 0]))
          buffered = b""
          while True:
              chunk = connection.recv(4096)
              if not chunk:
                  break
              buffered += chunk
              while len(buffered) >= 4 and len(buffered) >= 4 + (buffered[2] << 8 | buffered[3]):
                  length = buffered[2] << 8 | buffered[3]
                  if buffered[1] == 0x53:
                      connection.sendall(bytes([1, 0x53, 80, 24, 0, 0, 0, 1]) + b">")
                  if buffered[1] == 0x49:
                      with open(output, "ab") as typed:
                          typed.write(buffered[4:4 + length])
                  buffered = buffered[4 + length:]
      connection.close()
  while True:
      connection, _ = server.accept()
      threading.Thread(target=serve, args=(connection,), daemon=True).start()
  """

  init(home: AgentHome? = nil) async throws {
    root = try keeperScratch()
    let directory = root.appending(path: "build")
    try SecureFile.ensureDirectory(directory)
    output = root.appending(path: "typed")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/python3")
    process.arguments = ["-I", "-c", Self.script, directory.path, output.path, home == nil ? "working" : "idle"]
    // Never the test's own pipes: a keeper left running would keep the test runner waiting for their end.
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    self.process = process
    let identity = home.map { home in
      let pid = process.processIdentifier
      let runner = FakeCommandRunner { request in
        if request.executable == "/bin/ps", request.arguments.first == "-axo" {
          return .ok("20001 \(pid) -zsh\n30001 20001 claude")
        }
        return home.respondCommon(request)
      }
      return KeeperIdentity(
        runner: runner,
        claude: home.claude(runner: runner),
        codex: home.codex(),
        worktrees: WorktreeResolver(runner: runner)
      )
    }
    let source = KeeperSource(
      path: root.path,
      managedSend: home != nil,
      keyboard: true,
      identity: identity,
      broadcastProcess: AgentHome.broadcastProcess
    )
    self.source = source
    follower = Task { for await _ in source.changes() {} }
    do {
      let ready = URL(filePath: output.path + ".ready")
      try await eventually(timeout: .seconds(30)) { FileManager.default.fileExists(atPath: ready.path) }
      try await eventually(timeout: .seconds(30)) {
        await source.discover().first?.capabilities.contains(.sendKeys) == true
      }
    } catch {
      close()
      throw error
    }
  }

  func typed() -> String {
    (try? String(contentsOf: output, encoding: .utf8)) ?? ""
  }

  func close() {
    follower.cancel()
    process.terminate()
    try? FileManager.default.removeItem(at: root)
  }
}
