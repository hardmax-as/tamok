import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol

/// A scripted in-memory host connection for tests. `reply` answers each sent frame.
actor FakeTransport: HostTransport {
  typealias Reply = @Sendable (ClientFrame) -> [ServerFrame]

  let index: Int
  private let reply: Reply
  private let connectError: ConnectionError?
  private let queue = FrameQueue<Result<ServerFrame, ConnectionError>>()
  private(set) var sent: [ClientFrame] = []
  private(set) var closed = false
  /// Sends fail as if the socket were gone, before the receive loop notices (TAM-182).
  private var refusesSends = false

  init(index: Int, connectError: ConnectionError? = nil, reply: @escaping Reply) {
    self.index = index
    self.connectError = connectError
    self.reply = reply
  }

  func connect() async throws(ConnectionError) {
    if let connectError {
      throw connectError
    }
  }

  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    guard !closed else {
      throw .closed
    }
    guard !refusesSends else {
      throw .transport("socket gone")
    }
    sent.append(frame)
    for answer in reply(frame) {
      await queue.push(.success(answer))
    }
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    guard let next = await queue.next() else {
      throw .closed
    }
    return try next.get()
  }

  func close() async {
    closed = true
    await queue.close()
  }

  /// Delivers a frame as if the host sent it.
  func deliver(_ frame: ServerFrame) async {
    await queue.push(.success(frame))
  }

  func refuseSends() {
    refusesSends = true
  }

  /// Breaks the connection with an error.
  func fail(_ error: ConnectionError) async {
    await queue.push(.failure(error))
  }
}

/// Makes a fresh `FakeTransport` per connection attempt and remembers them.
final nonisolated class FakeHostFactory: Sendable {
  private let transports = Mutex<[FakeTransport]>([])
  private let script: @Sendable (Int) -> (ConnectionError?, FakeTransport.Reply)

  init(script: @escaping @Sendable (Int) -> (ConnectionError?, FakeTransport.Reply)) {
    self.script = script
  }

  /// Every attempt answers hello with `snapshot` and ping with pong.
  convenience init(snapshot: @escaping @Sendable (Int, Hello) -> ServerFrame?) {
    self.init { index in
      (nil, { frame in
        switch frame {
        case let .hello(hello): snapshot(index, hello).map { [$0] } ?? []
        case let .ping(nonce): [.pong(nonce: nonce)]
        default: []
        }
      })
    }
  }

  var all: [FakeTransport] {
    transports.withLock { $0 }
  }

  func make() -> any HostTransport {
    transports.withLock { list in
      let index = list.count
      let (error, reply) = script(index)
      let transport = FakeTransport(index: index, connectError: error, reply: reply)
      list.append(transport)
      return transport
    }
  }
}

nonisolated enum Fixtures {
  static func session(_ id: String, _ state: SessionState, age: TimeInterval = 0) -> SessionSummary {
    SessionSummary(
      id: id, title: id, agent: "claude", source: "zmx", cwd: nil, state: state,
      statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 1_000_000 - age),
      capabilities: [.sendText, .sendKeys, .answerPermission]
    )
  }

  static let fast = HostConnection.Configuration(
    requestTimeout: .milliseconds(300),
    heartbeatInterval: .seconds(60),
    staleAfter: .seconds(120),
    backoffBase: .milliseconds(10),
    backoffMax: .milliseconds(40),
    jitter: false,
    offlineAfterAttempts: 3
  )
}

/// Polls until `condition` holds or the timeout passes.
@MainActor
func eventually(
  timeout: Duration = .seconds(3),
  _ condition: @MainActor () async -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while ContinuousClock.now < deadline {
    if await condition() {
      return true
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return await condition()
}
