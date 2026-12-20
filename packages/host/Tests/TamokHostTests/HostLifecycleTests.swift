import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct HostLifecycleTests {
  /// Together these exercise every disconnect and cursor and both winners of a prompt deadline.
  static func seeds() throws -> [UInt64] {
    let environment = ProcessInfo.processInfo.environment
    guard let raw = environment["TAMOK_LIFECYCLE_SEED"] else { return [0, 1, 2, 6, 8, 12] }
    let first = try #require(UInt64(raw))
    let count = try #require(Int(environment["TAMOK_LIFECYCLE_COUNT"] ?? "1"))
    try #require(count > 0 && UInt64(count - 1) <= UInt64.max - first)
    return (0 ..< count).map { first + UInt64($0) }
  }

  @Test(.serialized, arguments: try seeds())
  func lifecycle(seed: UInt64) async throws {
    let plan = LifecyclePlan(seed: seed)
    let events = plan.events.map { String(describing: $0) }.joined(separator: ", ")
    let trace = "Lifecycle seed \(seed): \(plan.disconnect), \(plan.cursor), \(events)\n"
    FileHandle.standardError.write(Data(trace.utf8))
    try await withHost { host, clock in
      try await Scenario(host: host, clock: clock, plan: plan).run()
    }
  }

  @Test func helloDeadlineClosesAnIdleSocket() async throws {
    try await withHost { host, clock in
      let device = try await host.pairDevice()
      let socket = host.connect(token: device.token)
      defer { socket.close() }
      try await eventually { clock.sleepers(dueIn: ClientConnection.helloTimeout) == 1 }
      clock.advance(by: ClientConnection.helloTimeout)
      await socket.expectServerClose { _ in Issue.record("Unexpected frame before hello") }
    }
  }

  private func withHost(_ operation: (TestHost, LifecycleClock) async throws -> Void) async throws {
    let clock = LifecycleClock()
    let host = try await TestHost.start(hookTimeout: Scenario.holdTime, clock: clock)
    defer {
      try? FileManager.default.removeItem(at: host.home)
      try? FileManager.default.removeItem(at: host.runtime.config.dataDirectory)
    }
    do {
      try await operation(host, clock)
      try await eventually { await host.runtime.server.liveClients.count < 1 }
    } catch {
      await host.stop()
      throw error
    }
    await host.stop()
  }
}

private final class Scenario {
  static let holdTime = Duration.seconds(2)

  private struct Prompt {
    let session: String
    let permission: String
    let reply: Task<Data, any Error>
    var pending = true
  }

  let host: TestHost
  let clock: LifecycleClock
  let plan: LifecyclePlan
  private var prompts: [Int: Prompt] = [:]

  init(host: TestHost, clock: LifecycleClock, plan: LifecyclePlan) {
    self.host = host
    self.clock = clock
    self.plan = plan
  }

  func run() async throws {
    let device = try await host.pairDevice()
    let control = host.connect(token: device.token)
    let mobile = host.connect(token: device.token)
    defer { mobile.close(); control.close() }
    try await control.hello(deviceId: device.deviceId)
    let base = try await control.receive { $0.seq }
    let clients = host.runtime.server.liveClients
    try await eventually { await clients.count == 2 }
    var checkpoint = base
    if plan.disconnect != .beforeHello {
      try await mobile.hello(deviceId: device.deviceId)
      checkpoint = try await mobile.receive { $0.seq }
      if plan.disconnect == .afterSubscribe {
        try await mobile.send(.subscribe(sessionId: "fixture:docs", transcript: false, screen: true))
        _ = try await mobile.receive { $0.screenSnapshot }
      }
    }
    if plan.disconnect != .whileHolding {
      mobile.close()
    }
    for event in plan.events {
      switch event {
      case let .arrive(index):
        try await arrive(index, control: control)
        if plan.disconnect == .whileHolding, prompts.count == 1 {
          mobile.close()
        }
      case let .answer(index):
        try await answer(index, control: control)
      case .expire:
        try await expire()
      case .revoke:
        try await revokeReader()
      }
      let expected = Set(prompts.values.filter(\.pending).map(\.permission))
      let actual = await host.runtime.broker.held.map(\.request.id)
      try #require(actual.count == expected.count && Set(actual) == expected)
    }

    for index in prompts.keys.sorted() {
      let prompt = try #require(prompts[index])
      try #require(!prompt.pending)
      let result = try await sendAnswer(prompt, id: "again-\(index)", control: control)
      #expect(result?.code == .stalePrompt)
    }
    #expect(await host.runtime.broker.held.isEmpty)
    try await changeFixture("disconnected")
    try await checkResume(device, checkpoint: checkpoint)
  }

  private func arrive(_ index: Int, control: WSClient) async throws {
    await host.addIdentifiedSession("lifecycle-\(index)", id: "lifecycle-\(index)")
    let body = Data("""
    {"hook_event_name":"PermissionRequest","session_id":"lifecycle-\(index)","tool_name":"Bash",\
    "cwd":"/fixture/lifecycle-\(index)","tool_input":{"command":"pwd"}}
    """.utf8)
    let reply = Task { [host] in
      let (data, response) = try await host.post("/hooks/claude/permission-request", body: body)
      try #require(response.statusCode == 200)
      return data
    }
    let session = try await control.receive { frame in
      frame.updatedSession.flatMap { $0.id == "fixture:lifecycle-\(index)" && $0.pendingPermission != nil ? $0 : nil }
    }
    let permission = try #require(session.pendingPermission)
    prompts[index] = Prompt(session: session.id, permission: permission.id, reply: reply)
    let count = prompts.values.count(where: \.pending)
    let clock = clock
    try await eventually { clock.sleepers(dueIn: Self.holdTime) == count }
  }

  private func sendAnswer(_ prompt: Prompt, id: String, control: WSClient) async throws -> WireError? {
    try await control.send(.answerPermission(
      requestId: id, sessionId: prompt.session, permissionId: prompt.permission, decision: .deny(message: nil)
    ))
    return try await control.receive { $0.writeResult(id) }
  }

  private func answer(_ index: Int, control: WSClient) async throws {
    let prompt = try #require(prompts[index])
    let result = try await sendAnswer(prompt, id: "answer-\(index)", control: control)
    if prompt.pending {
      try #require(result == nil)
      let body = try await JSONDecoder().decode(JSONValue.self, from: prompt.reply.value)
      #expect(body["hookSpecificOutput"]?["decision"]?["behavior"] == .string("deny"))
      prompts[index]?.pending = false
    } else {
      #expect(result?.code == .stalePrompt)
    }
  }

  private func expire() async throws {
    clock.advance(by: Self.holdTime)
    let broker = host.runtime.broker
    try await eventually { await broker.held.isEmpty }
    for index in prompts.keys.sorted() {
      guard let prompt = prompts[index], prompt.pending else { continue }
      #expect(try await prompt.reply.value.isEmpty)
      prompts[index]?.pending = false
    }
  }

  private func revokeReader() async throws {
    let device = try await host.pairDevice(name: "Disposable reader")
    let reader = host.connect(token: device.token)
    defer { reader.close() }
    try await reader.hello(deviceId: device.deviceId)
    // Drain startup frames before revoking. A later fixture delta must never reach this socket.
    try await reader.send(.ping(nonce: 1))
    _ = try await reader.receive { $0.pongNonce }
    try #require(try await host.runtime.devices.revoke(id: device.deviceId))
    try await changeFixture("revoked")
    await reader.expectServerClose { _ in Issue.record("Revoked reader received an application frame") }
  }

  private func changeFixture(_ marker: String) async throws {
    try await host.fixture.setState(.working, preview: marker, sessionID: "docs")
    let registry = host.runtime.registry
    try await eventually { await registry.session("fixture:docs")?.preview == marker }
  }

  private func checkResume(_ device: PairResponse, checkpoint: UInt64) async throws {
    let current = await host.runtime.registry.currentSeq
    let last: UInt64? = switch plan.cursor {
    case .fresh: nil
    case .checkpoint: checkpoint
    case .current: current
    case .tooOld: 0
    case .future: current + 1
    }
    let socket = host.connect(token: device.token)
    defer { socket.close() }
    try await socket.hello(deviceId: device.deviceId, lastSeq: last)
    try await socket.send(.ping(nonce: 2))
    let frames = try await socket.receive(until: { $0.last?.pongNonce == 2 }).filter { $0.seq != nil }
    switch plan.cursor {
    case .fresh, .tooOld, .future:
      try #require(frames.count == 1)
      guard case let .snapshot(seq, sessions) = frames[0] else { throw TimeoutError() }
      #expect(seq == current)
      #expect(sessions.first { $0.id == "fixture:docs" }?.preview == "disconnected")
    case .checkpoint, .current:
      let from = try #require(last)
      try #require(from <= current)
      #expect(frames.compactMap(\.seq) == (from ..< current).map { $0 + 1 })
      for frame in frames {
        if case .snapshot = frame {
          Issue.record("Expected buffered deltas")
        }
      }
    }
    try await changeFixture("resumed")
    let update = try await socket.receive { $0.seq == nil ? nil : $0 }
    #expect(update.seq == current + 1)
    #expect(update.updatedSession?.preview == "resumed")
  }
}
