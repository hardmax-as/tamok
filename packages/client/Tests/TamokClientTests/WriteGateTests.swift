import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// A required app update blocks every write and no read, whichever way it leaves the app.
@Suite(.timeLimit(.minutes(5)))
struct WriteGateTests {
  /// Every frame that still goes out while an update is required. Everything else is a write.
  ///
  /// A new frame belongs here only if it reads, or keeps the connection or notifications alive. `sendKey` is not
  /// listed: only Esc, the Stop button, goes through.
  private static let allowed: Set<String> = [
    "hello", "ping", "subscribe", "unsubscribe", "viewing", "registerPushToken", "registerPushRelay",
    "liveActivityToken", "requestTestPush", "readStartOptions", "readCodexConversation", "searchAgentSessions",
    "readApprovalPage", "readTerminalHistory", "readSendReceipt", "readSubagent", "readTranscriptPage", "readChanges",
    "readPullRequest", "readDiff", "readBranchDiff", "readRepoLogo", "readWorktreeCleanup", "listGroups",
    "readLocalModels", "readSettings", "planHooks", "readNjunisInstallStatus", "readFile", "cancelResumeClaim",
    "revokeDevice", "cancelModelSwitch",
  ]

  /// Frames without a golden fixture. All of them are sent below.
  private static let withoutFixture: [ClientFrame] = [
    .ping(nonce: 1), .unsubscribe(sessionId: "a"), .readStartOptions(requestId: "r", repoId: "a", path: "/a"),
    .liveActivityToken(token: "00", environment: .sandbox, active: true),
  ]

  private static let packages = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  private func closedGate() -> WriteGate {
    let gate = WriteGate()
    gate.require(AppVersion("1.0.9"))
    return gate
  }

  /// The names of every `ClientFrame` case, from its source.
  private static func frameNames() throws -> Set<String> {
    let source = try String(
      contentsOf: packages.appending(path: "protocol/Sources/TamokProtocol/Protocol.swift"), encoding: .utf8
    )
    let start = try #require(source.range(of: "public enum ClientFrame"))
    let end = try #require(source.range(of: "// MARK: - Host → client"))
    return Set(source[start.upperBound ..< end.lowerBound].matches(of: /\n {2}case (\w+)\(/).map { String($0.1) })
  }

  private static func name(of frame: ClientFrame) throws -> String {
    let object = try JSONSerialization.jsonObject(with: WireCoding.wireEncoder().encode(frame))
    return try #require((object as? [String: Any])?.keys.first)
  }

  /// Every client frame in the golden fixtures, and the few that have none.
  private static func everyFrame() throws -> [ClientFrame] {
    let files = try FileManager.default.contentsOfDirectory(
      at: packages.appending(path: "protocol/Fixtures"), includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "json" }
    return try files.flatMap { file -> [ClientFrame] in
      let content = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
      let frames = content as? [Any] ?? [content]
      return frames.filter { $0 is [String: Any] }.compactMap { frame in
        (try? JSONSerialization.data(withJSONObject: frame)).flatMap {
          try? WireCoding.decoder().decode(ClientFrame.self, from: $0)
        }
      }
    } + withoutFixture
  }

  /// Fails when a new frame has neither a fixture nor a place in `withoutFixture`, and when one goes out that is not on
  /// the list of what stays allowed.
  @Test func onlyReadsReachTheSocketWhileAnUpdateIsRequired() async throws {
    let frames = try Self.everyFrame()
    #expect(try Set(frames.map(Self.name)) == Self.frameNames())
    let transport = FakeTransport(index: 0) { _ in [] }
    let gated = GatedTransport(base: transport, gate: closedGate())
    for frame in frames {
      let name = try Self.name(of: frame)
      let before = await transport.sent.count
      var refusal: ConnectionError?
      do {
        try await gated.send(frame)
      } catch {
        refusal = error
      }
      let passed = await transport.sent.count > before
      let isStop = if case .sendKey(_, _, .escape, _) = frame {
        true
      } else {
        false
      }
      #expect(passed == (Self.allowed.contains(name) || isStop), "\(name)")
      #expect(refusal == (passed ? nil : .updateRequired), "\(name)")
    }
  }

  @Test func anOpenGateLetsEverythingThrough() async throws {
    let frames = try Self.everyFrame()
    let transport = FakeTransport(index: 0) { _ in [] }
    let gate = closedGate()
    gate.require(nil)
    let gated = GatedTransport(base: transport, gate: gate)
    for frame in frames {
      try await gated.send(frame)
    }
    #expect(await transport.sent == frames)
  }

  @Test func onlyEscapeStopsAnAgent() {
    for key in TerminalKey.allCases {
      let frame = ClientFrame.sendKey(requestId: "r", sessionId: "a", key: key)
      #expect(frame.needsCurrentVersion == (key != .escape), "\(key)")
    }
  }

  /// Through the real connection: writes are refused, reads and Stop work, and the connection stays up.
  @Test func aConnectionKeepsReadingWhileWritesAreRefused() async throws {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .sendKey(id, _, _, _), let .readChanges(id, _), let .sendText(id, _, _, _):
          [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let gate = closedGate()
    let store = HostStore(writeGate: gate)
    let connection = HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) { factory.make() }
    let client = ConnectionHostClient(connection: connection)
    await connection.start()
    #expect(await eventually { store.connection == .live })

    await #expect(throws: ConnectionError.updateRequired) { try await client.sendText("hello", sessionId: "a") }
    await #expect(throws: ConnectionError.updateRequired) { try await client.sendKey(.enter, sessionId: "a") }
    await #expect(throws: ConnectionError.updateRequired) {
      try await client.answer(permissionId: "p", decision: .allow, sessionId: "a")
    }
    await #expect(throws: ConnectionError.updateRequired) {
      _ = try await client.uploadAttachment(name: "a.txt", data: Data("a".utf8), sessionId: "a")
    }
    #expect(store.pendingWrites.isEmpty)
    #expect(!ConnectionError.updateRequired.mayHaveWrittenToSession)

    await client.subscribe(sessionId: "a")
    try await client.readChanges(sessionId: "a")
    try await client.sendKey(.escape, sessionId: "a")
    #expect(store.connection == .live)
    #expect(factory.all.count == 1)

    gate.require(nil)
    try await client.sendText("hello", sessionId: "a")
    let sent = await factory.all[0].sent
    #expect(sent.count(where: \.needsCurrentVersion) == 1)
    await connection.stop()
  }

  // MARK: The other ways out

  @Test func automationsCanBeReadButNotChanged() async throws {
    let endpoint = try HostEndpoint(userInput: "gate-automations.test")
    let client = AutomationsClient(endpoint: endpoint, token: "t", session: .refusing(), writeGate: closedGate())
    await #expect(throws: AutomationsClientError.updateRequired) { _ = try await client.delete(id: "a") }
    await #expect(throws: AutomationsClientError.updateRequired) { _ = try await client.toggle(id: "a", enabled: true) }
    await #expect(throws: AutomationsClientError.updateRequired) { _ = try await client.runNow(id: "a") }
    // The list goes out, and here meets a host that is not there.
    await #expect(throws: AutomationsClientError.hostUnreachable(URLError.Code.cannotFindHost.shortReason)) {
      _ = try await client.list()
    }
  }

  @Test func handoffsAreRefused() async throws {
    let endpoint = try HostEndpoint(userInput: "gate-handoff.test")
    let client = SessionHandoffClient(endpoint: endpoint, token: "t", session: .refusing(), writeGate: closedGate())
    await #expect(throws: SessionHandoffClientError.updateRequired) {
      _ = try await client.exportHandoff(HandoffExportRequest(sessionId: "zmx:a"))
    }
  }

  @Test func noTunnelOpens() async throws {
    let sockets = CountingTunnelFactory()
    let manager = PortForwardManager(socketFactory: sockets, writeGate: closedGate())
    let endpoint = try PortForwardEndpoint(
      hostId: "h", hostName: "studio", tunnelURL: #require(URL(string: "wss://studio.test/v1/tunnels/tcp")), token: "t"
    )
    let forward = await manager.openForward(
      endpoint: endpoint, sessionId: "a", port: ListeningPort(port: 3000, host: "127.0.0.1")
    )
    #expect(forward.status == .failed(WriteGate.refusal))
    #expect(sockets.opened.withLock { $0 } == 0)
  }

  /// Every file that opens a connection of its own. A new one must go through the write gate if it can write to a Mac,
  /// and is then added here.
  @Test func noOtherFileTalksToTheNetwork() throws {
    let reviewed: Set = [
      "HostTransport.swift", // The WebSocket, behind GatedTransport.
      "AutomationsClient.swift", "SessionHandoffClient.swift", "PortForwardClient.swift", // Behind the gate.
      "HostSettingsClient.swift", // Reads a host's health.
      "Pairing.swift", // Pairs a Mac, which reading needs.
      "PushRelayRegistrar.swift", // Notifications, not a Mac.
      "AppUpdateClient.swift", "FeedbackEndpoint.swift", "FeedbackDiagnostics.swift", // Not a Mac.
    ]
    let repository = Self.packages.deletingLastPathComponent()
    let opensConnection = [
      "URLRequest(", ".webSocketTask(", ".bytes(from", ".data(from", ".dataTask(", ".upload(", "NWConnection(",
    ]
    let writers = /\b(AutomationsClient|SessionHandoffClient|PortForwardManager)\(.*/
    var found: Set<String> = []
    for folder in ["packages/client/Sources", "apps/ios/Tamok"] {
      let files = try #require(FileManager.default.enumerator(
        at: repository.appending(path: folder), includingPropertiesForKeys: nil
      ))
      for case let file as URL in files where file.pathExtension == "swift" {
        let source = try String(contentsOf: file, encoding: .utf8)
        if opensConnection.contains(where: source.contains) {
          found.insert(file.lastPathComponent)
        }
        guard folder.hasPrefix("apps") else { continue }
        for match in source.matches(of: writers) {
          #expect(match.0.contains("writeGate:"), "\(file.lastPathComponent): \(match.0)")
        }
      }
    }
    #expect(found == reviewed)
  }
}

private final nonisolated class CountingTunnelFactory: TunnelWebSocketFactory {
  let opened = Mutex(0)

  func open(endpoint _: PortForwardEndpoint) async throws -> any TunnelWebSocketConnection {
    opened.withLock { $0 += 1 }
    throw URLError(.cannotConnectToHost)
  }
}

private extension URLSession {
  /// A session whose every request fails without touching the network.
  static func refusing() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RefusingURLProtocol.self]
    return URLSession(configuration: configuration)
  }
}

private final nonisolated class RefusingURLProtocol: URLProtocol {
  override static func canInit(with _: URLRequest) -> Bool {
    true
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
  }

  override func stopLoading() {}
}
