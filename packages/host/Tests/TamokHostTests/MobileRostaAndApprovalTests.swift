import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct MobileRostaAndApprovalTests {
  @Test func claudeAskHeaderAndTypeSomethingElseQuestionMatchesTranscriptAndAnswers() async throws {
    let screen = """
    ────────────────────────────────────────────────────────
      Ask · User Role

      │ Which role should this collaborator have in the workspace?
      ❯ 1. Admin (Recommended)
           Full access including billing and member management.
        2. Editor only
           Can edit and approve content without admin settings.
        3. Type something else

      ↑/↓ to navigate · enter to select · esc to cancel
    """
    let dialog = try #require(ScreenDialog.parse(screen))
    #expect(dialog.questionHeader == "User Role")
    #expect(dialog.questionLines == "Which role should this collaborator have in the workspace?")
    #expect(dialog.choices == ["Admin (Recommended)", "Editor only", "Type something else"])

    let transcript = JSONTest.line([
      "type": "assistant",
      "sessionId": ZmxSourceTests.sessionID,
      "message": ["content": [[
        "type": "tool_use",
        "id": "ask-modern-1",
        "name": "AskUserQuestion",
        "input": ["questions": [[
          "header": "User Role",
          "question": "Which role should this collaborator have in the workspace?",
          "options": [
            ["label": "Admin (Recommended)", "description": "Full access including billing and member management."],
            ["label": "Editor only", "description": "Can edit and approve content without admin settings."],
          ],
        ]]],
      ]]],
    ])
    let world = try ZmxSourceTests.makeWorld(claudeTranscript: transcript, screens: ["supa-claude": screen])
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let card = try #require(row.pendingPermission)
    #expect(card.tool == "AskUserQuestion")
    #expect(!card.isScreenDialog)
    #expect(!card.requiresMacReview)
    #expect(row.capabilities.contains(.answerPermission))
    #expect(card.permits(.answer("Admin (Recommended)")))
    #expect(card.permits(.customAnswer("Viewer only")))

    try await world.source.answer(
      permissionID: card.id, decision: .answer("Admin (Recommended)"), sessionID: row.id
    )
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "1")])
  }

  @Test func autoDiscoveredRostaEnablesManagedSendAndRawKeysUnlessDisabled() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rosta-auto-send-" + UUID().uuidString,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let fakeHost = temp.appendingPathComponent("bin/tamok-host")
    let siblingKeeper = temp.appendingPathComponent("bin/tamok-keeper")

    let auto = try HostConfig.load(
      environment: ["TAMOK_DATA_DIR": temp.path],
      executable: fakeHost,
      isVerifiedKeeper: { $0 == siblingKeeper.path }
    )
    #expect(auto.keeper?.managedSend == true)
    #expect(auto.keeper?.rawKeys == true)
    #expect(auto.keeper?.start?.executable == siblingKeeper.path)

    let optOut = try HostConfig.load(
      environment: ["TAMOK_DATA_DIR": temp.path, "TAMOK_KEEPER_MANAGED_SEND": "0"],
      executable: fakeHost,
      isVerifiedKeeper: { $0 == siblingKeeper.path }
    )
    #expect(optOut.keeper?.managedSend == false)
    #expect(optOut.keeper?.rawKeys == false)
    #expect(optOut.keeper?.start == nil)

    // Explicit TAMOK_KEEPER_DIRECTORY keeps opt-in managedSend=false by default.
    let explicit = try HostConfig.load(
      environment: ["TAMOK_DATA_DIR": temp.path, "TAMOK_KEEPER_DIRECTORY": temp.path],
      executable: fakeHost,
      isVerifiedKeeper: { $0 == siblingKeeper.path }
    )
    #expect(explicit.keeper?.managedSend == false)
    #expect(explicit.keeper?.rawKeys == false)
    #expect(explicit.keeper?.start == nil)
  }

  @Test func keeperDirectoryScansPrimaryAndCompanionRoots() throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let primary = root.appending(path: "primary")
    let workspace = root.appending(path: "workspace")
    try SecureFile.ensureDirectory(primary)
    try SecureFile.ensureDirectory(workspace)
    let firstDir = primary.appending(path: "r-primary01")
    let secondDir = workspace.appending(path: "r-workspace02")
    try SecureFile.ensureDirectory(firstDir)
    try SecureFile.ensureDirectory(secondDir)
    let firstSock = try keeperListener(firstDir.appending(path: "keeper.v1"))
    let secondSock = try keeperListener(secondDir.appending(path: "keeper.v1"))
    defer {
      try? firstSock.close()
      try? secondSock.close()
    }

    let directory = KeeperDirectory(path: primary.path, extraPaths: [workspace.path])
    #expect(directory.isAvailable)
    let endpoints = directory.endpoints()
    #expect(Set(endpoints.keys) == ["r-primary01", "r-workspace02"])
    #expect(try directory.contains(#require(endpoints["r-primary01"]), name: "r-primary01"))
    #expect(try directory.contains(#require(endpoints["r-workspace02"]), name: "r-workspace02"))
  }

  @Test func companionRostaDirectoriesIncludeWorkspaceAndStandalonePeers() {
    #if os(macOS)
      let support = URL(fileURLWithPath: "/Users/example/Library/Application Support", isDirectory: true)
      let standalone = support.appendingPathComponent("Tamok", isDirectory: true)
      let standalonePeers = RostaAutoDiscovery.companionRostaDirectories(
        primaryDirectory: standalone.appendingPathComponent("rosta", isDirectory: true).path,
        dataDirectory: standalone,
        environment: [:]
      )
      #expect(standalonePeers == [
        "/Users/example/Library/Application Support/com.hardmax.tamok.workspace/Host/rosta",
      ])

      let workspace = support.appendingPathComponent("com.hardmax.tamok.workspace/Host", isDirectory: true)
      let workspacePeers = RostaAutoDiscovery.companionRostaDirectories(
        primaryDirectory: workspace.appendingPathComponent("rosta", isDirectory: true).path,
        dataDirectory: workspace,
        environment: [:]
      )
      #expect(workspacePeers == ["/Users/example/Library/Application Support/Tamok/rosta"])
    #endif
  }

  @Test func keeperPreferredLaunchDirectoryPrefersObservedWorkspaceRostaRoot() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let standalone = root.appending(path: "Tamok/rosta")
    let workspace = root.appending(path: "\(KeeperSigning.workspaceIdentifier)/Host/rosta")
    try SecureFile.ensureDirectory(standalone)
    try SecureFile.ensureDirectory(workspace)
    let source = KeeperSource(path: standalone.path, extraPaths: [workspace.path], managedSend: true, rawKeys: true)
    #expect(await source.preferredLaunchDirectory() == workspace.path)

    let fallbackOnly = KeeperSource(path: standalone.path, extraPaths: [], managedSend: true, rawKeys: true)
    #expect(await fallbackOnly.preferredLaunchDirectory() == standalone.path)
  }

  @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
  func longMultilineMessageChunksSafelyAcross512ByteFramesAndRetriesPtyBusy() async throws {
    let keeper = try await FakeRawInputKeeper()
    defer { keeper.close() }
    let longMessage = (1 ... 45).map {
      "• Item \($0): https://example.com/products/element-2-0?variant=\($0)&ref=tamok-long-paste-test-0123456789"
    }.joined(separator: "\n")
    #expect(longMessage.utf8.count > 4500)
    try await keeper.source.send(text: longMessage, sessionID: "longpane")
    let received = keeper.received()
    #expect(received == "\u{1B}[200~" + longMessage + "\u{1B}[201~\r")
    #expect(keeper.maxChunkLength() <= KeeperSource.maxRawChunkBytes)
    #expect(KeeperSource.pasteSettleDelay(byteCount: 100) == .milliseconds(150))
    #expect(KeeperSource.pasteSettleDelay(byteCount: 5500) == .milliseconds(400))
    #expect(KeeperSource.pasteSettleDelay(byteCount: 20000) == .milliseconds(600))
  }

  @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
  func pairedDeviceCanInterruptAutoDiscoveredRawKeysKeeperWithoutTerminalDevicesList() async throws {
    let keeper = try await FakeRawInputKeeper(state: "working")
    defer { keeper.close() }
    let host = try await TestHost.start(configure: { config in
      var observation = HostConfig.KeeperObservation(directory: keeper.root.path, only: false)
      observation.managedSend = true
      observation.rawKeys = true
      config.keeper = observation
    })
    defer { Task { await host.stop() } }
    await host.runtime.register([keeper.source])
    let row = try await eventuallyValue { await host.runtime.server.registry.session("keeper:longpane") }
    #expect(row.terminalInstance == nil)
    #expect(row.capabilities.contains(.sendKeys))

    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.send(.hello(Hello(deviceId: device.deviceId, lastSeq: nil)))
    try await client.send(.sendKey(requestId: "stop-1", sessionId: row.id, key: .escape, terminalInstance: nil))
    let error = try await client.receive(timeout: .seconds(15)) { frame -> WireError?? in
      if case let .writeResult("stop-1", error) = frame {
        return .some(error)
      }
      return nil
    }
    #expect(error == nil)
    #expect(keeper.received() == "\u{1B}")
  }

  @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
  func multilineSendNeverDropsEnterDuringConcurrentScreenPolling() async throws {
    let keeper = try await FakeRawInputKeeper(state: "idle", screenDelayMs: 30)
    defer { keeper.close() }
    let host = try await TestHost.start(configure: { config in
      var observation = HostConfig.KeeperObservation(directory: keeper.root.path, only: false)
      observation.managedSend = true
      observation.rawKeys = true
      config.keeper = observation
      config.screenInterval = .milliseconds(25)
    })
    defer { Task { await host.stop() } }
    await host.runtime.register([keeper.source])
    let row = try await eventuallyValue { await host.runtime.server.registry.session("keeper:longpane") }

    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.send(.hello(Hello(deviceId: device.deviceId, lastSeq: nil)))
    try await client.send(.subscribe(sessionId: row.id, transcript: false, screen: true))
    // Keep concurrent screen polling hot while sending multiple multiline messages.
    let poller = Task {
      while !Task.isCancelled {
        _ = try? await keeper.source.screen(sessionID: "longpane")
      }
    }
    defer { poller.cancel() }

    let message = "Bug report with screenshot\n\"/Users/demo/photo-1.jpg\"\n\"/Users/demo/photo-2.jpg\""
    for index in 1 ... 3 {
      let reqID = "send-\(index)"
      try await client.send(.sendText(requestId: reqID, sessionId: row.id, text: message))
      let error = try await client.receive(timeout: .seconds(15)) { frame -> WireError?? in
        if case let .writeResult(id, error) = frame, id == reqID {
          return .some(error)
        }
        return nil
      }
      #expect(error == nil)
    }
    let expected = String(repeating: "\u{1B}[200~" + message + "\u{1B}[201~\r", count: 3)
    #expect(keeper.received() == expected)
  }

  @Test func zmxSendChunksLargePastesAt512BytesWhenEnterDelayEnabled() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    _ = try await world.source.discover()
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let payload = String(repeating: "abcde12345", count: 220)
    try await world.source.send(text: payload, sessionID: row.id)
    let writes = world.transport.writes.filter { $0.target == "supa-claude" }
    #expect(writes.count >= 6)
    #expect(writes.dropLast().allSatisfy { $0.bytes.utf8.count <= ZmxSource.pasteChunkLimit })
    #expect(writes.map(\.bytes).joined() == "\u{1B}[200~" + payload + "\u{1B}[201~\r")
  }

  private func eventuallyValue<T: Sendable>(_ read: @Sendable () async -> T?) async throws -> T {
    let deadline = ContinuousClock.now + .seconds(15)
    while ContinuousClock.now < deadline {
      if let value = await read() {
        return value
      }
      try await Task.sleep(for: .milliseconds(40))
    }
    throw TimeoutError()
  }
}

/// Fake Rosta keeper that enforces a <= 1024-byte single-write ceiling (matching macOS PTY `TTYHOG`),
/// injects one zero-byte PTY-busy (`0x46`) response on the second chunk, and records all committed bytes.
private struct FakeRawInputKeeper {
  let root: URL
  let source: KeeperSource
  let process: Process
  let output: URL
  let maxChunkFile: URL
  let follower: Task<Void, Never>

  static let script = """
  import os, socket, sys, threading, time
  directory, output, max_chunk_file, state, screen_delay_ms = sys.argv[1:]
  delay_s = int(screen_delay_ms) / 1000.0
  os.chdir(directory)
  server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
  server.bind("keeper.v1")
  os.chmod("keeper.v1", 0o600)
  server.listen(16)
  open(output + ".ready", "w").close()
  busy_injected = False
  max_chunk = 0
  lock = threading.Lock()
  def serve(conn):
      global busy_injected, max_chunk
      header = conn.recv(4)
      if len(header) == 4 and header[1] == 0x57:
          conn.sendall(b"managed-send-v1\\n" + state.encode() + b"\\t\\t\\tclaude\\tLong\\tReady\\n")
          while conn.recv(64):
              pass
          conn.close()
          return
      if len(header) == 4 and header[1] == 0x53:
          if delay_s > 0:
              time.sleep(delay_s)
          conn.sendall(bytes([1, 0x53, 80, 24, 0, 0, 0, 1]) + b">")
          conn.close()
          return
      if len(header) == 4 and header[1] == 0x52:
          length = (header[2] << 8) | header[3]
          conn.sendall(bytes([1, 0x47, 0, 0]))
          buf = b""
          while len(buf) < length:
              chunk = conn.recv(length - len(buf))
              if not chunk:
                  conn.close()
                  return
              buf += chunk
          if length > 1024:
              conn.sendall(bytes([1, 0x55, 0, 0]))
              conn.close()
              return
          with lock:
              if not busy_injected and os.path.exists(output):
                  busy_injected = True
                  conn.sendall(bytes([1, 0x46, 0, 0]))
                  conn.close()
                  return
              max_chunk = max(max_chunk, length)
              with open(max_chunk_file, "w") as mf:
                  mf.write(str(max_chunk))
              with open(output, "ab") as f:
                  f.write(buf)
          conn.sendall(bytes([1, 0x54, 0, 0]))
          conn.close()
          return
      conn.close()
  while True:
      conn, _ = server.accept()
      threading.Thread(target=serve, args=(conn,), daemon=True).start()
  """

  init(state: String = "idle", screenDelayMs: Int = 0) async throws {
    root = try keeperScratch()
    let dir = root.appending(path: "longpane")
    try SecureFile.ensureDirectory(dir)
    output = root.appending(path: "received")
    maxChunkFile = root.appending(path: "maxchunk")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/python3")
    process.arguments = ["-I", "-c", Self.script, dir.path, output.path, maxChunkFile.path, state, "\(screenDelayMs)"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    self.process = process
    let source = KeeperSource(path: root.path, managedSend: true, rawKeys: true)
    self.source = source
    follower = Task { for await _ in source.changes() {} }
    do {
      let ready = URL(filePath: output.path + ".ready")
      try await eventually(timeout: .seconds(15)) { FileManager.default.fileExists(atPath: ready.path) }
      try await eventually(timeout: .seconds(15)) {
        await source.discover().first?.capabilities.contains(.sendKeys) == true
      }
    } catch {
      close()
      throw error
    }
  }

  func received() -> String {
    (try? String(contentsOf: output, encoding: .utf8)) ?? ""
  }

  func maxChunkLength() -> Int {
    Int(((try? String(contentsOf: maxChunkFile, encoding: .utf8)) ?? "0")
      .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
  }

  func close() {
    follower.cancel()
    process.terminate()
    try? FileManager.default.removeItem(at: root)
  }
}
