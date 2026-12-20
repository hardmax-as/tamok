import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalHistoryHostTests {
  @Test func keeperHistoryDecodesWideTerminalColumnsAbove160() throws {
    let payload = Data("earlier row\ncurrent row\n".utf8)
    var packet = Data(count: 16)
    packet[0] = 1
    packet[1] = 0x48
    packet[2] = 200
    packet[3] = 0
    var len = UInt32(payload.count).bigEndian
    withUnsafeBytes(of: &len) { packet.replaceSubrange(12 ..< 16, with: $0) }
    packet.append(payload)

    let instance = String(repeating: "a", count: 64)
    let page = try #require(try KeeperHistory.decode(packet, instance: instance, before: nil))
    #expect(page.columns == 200)
    #expect(page.text == "earlier row\ncurrent row\n")
    #expect(page.older == nil)
  }

  @Test func redrawingAlternateScreenOffersNoEarlierRows() async throws {
    let runner = FakeCommandRunner { request in
      switch request.arguments {
      case ["history", "fixture", "--vt", "--screen"]: .ok("\u{1B}[?25l\u{1B}[?1049hnew frame")
      case ["history", "fixture", "--screen"]: .ok("new frame")
      case ["history", "fixture", "--scrollback", String(TerminalHistory.scrollbackRows)]: .ok("old frame")
      default: nil
      }
    }
    let reader = ZmxHistory(binary: "/fixture/zmx", runner: runner)
    #expect(try await reader.read("fixture", size: nil) == nil)
  }

  @Test func checkedShortWindowsAndSizeLimits() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    for (window, active, outcome) in [
      ("before\ncurrent", "current", "history"),
      ("current", "current", "empty"),
      ("before\ncurrent", "changed", "history"),
      (String(repeating: "x", count: TerminalHistory.maxBytes + 1), "current", "smaller"),
      (String(repeating: "\n", count: TerminalHistory.maxRows), "", "smaller"),
      (String(repeating: "x", count: TerminalHistory.maxBytes + 1), "too wide", "failure"),
    ] {
      let runner = FakeCommandRunner { request in
        switch request.arguments {
        case ["ls"]: .ok("name=demo\tpid=1")
        case ["history", "demo", "--scrollback", String(TerminalHistory.scrollbackRows)]: .ok(window)
        case ["history", "demo", "--scrollback", "16"]: .ok(outcome == "failure" ? window : "older\ncurrent")
        case ["history", "demo", "--screen"]: .ok(active)
        default: .ok("")
        }
      }
      let source = ZmxConformance.makeSource(home: home, runner: runner)
      let session = try #require(try await source.discover().first)
      #expect(session.capabilities.contains(.readTerminalHistory))
      #expect(session.terminalInstance == nil)
      if outcome == "failure" {
        await #expect(throws: WireError.self) { try await source.terminalHistory(sessionID: session.id) }
      } else {
        let page = try await source.terminalHistory(sessionID: session.id)
        let expectedText = outcome == "smaller" ? "older\ncurrent" : window
        #expect(page?.text == (outcome == "empty" ? nil : expectedText))
      }
      let reads = runner.requests(ZmxConformance.zmx, ["history"])
      #expect((1 ... 4).contains(reads.count))
      #expect(reads.allSatisfy { $0.maxOutputBytes <= TerminalHistory.maxBytes && $0.timeout <= .seconds(2) })
      #expect(runner.requests(ZmxConformance.zmx, ["send"]).isEmpty)
    }
  }

  @Test(arguments: [".", "..", "--screen"])
  func historyRequiresAnExplicitSessionName(name: String) async {
    let runner = FakeCommandRunner { _ in .ok("other session") }
    let reader = ZmxHistory(binary: "/fixture/zmx", runner: runner)
    await #expect(throws: SourceError.notSupported) { try await reader.read(name, size: nil) }
    #expect(runner.requests.isEmpty)
  }

  @Test func reusedNameDiscardsTheCapturedWindow() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let pid = Mutex(21)
    let runner = FakeCommandRunner { request in
      switch request.arguments {
      case ["ls"]: return .ok("name=fixture\tpid=\(pid.withLock { $0 })\tcreated=1")
      case ["history", "fixture", "--scrollback", String(TerminalHistory.scrollbackRows)]:
        pid.withLock { $0 += 1 }
        return .ok("earlier\ncurrent")
      case ["history", "fixture", "--screen"]: return .ok("current")
      default: return .ok("")
      }
    }
    let source = ZmxConformance.makeSource(home: home, runner: runner)
    let session = try #require(try await source.discover().first)
    await #expect(throws: SourceError.stalePrompt) { try await source.terminalHistory(sessionID: session.id) }
  }

  @Test func repeatedReadsAreLimitedWithoutWritingToTheSession() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let socket = host.connect(token: device.token)
    defer { socket.close() }
    try await socket.hello(deviceId: device.deviceId)
    for index in 1 ... 4 {
      let id = String(index)
      try await socket.send(.readTerminalHistory(requestId: id, sessionId: "fixture:docs"))
      let accepted: Bool = try await socket.receive { frame in
        guard case let .writeResult(request, error) = frame, request == id else { return nil }
        if index == 4 {
          #expect(error?.code == .rateLimited)
        }
        return error == nil
      }
      #expect(accepted == (index <= 3))
    }
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.audit.entries().isEmpty)
  }

  /// Paired loopback host for scripts/test-terminal-history. Only zmx reads in the fixture's socket
  /// directory reach a subprocess. No automatic source detection, process enumeration or real agent homes.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_HISTORY_FIXTURE"] != nil))
  func serveDisposableHistory() async throws {
    let dir = try #require(ProcessInfo.processInfo.environment["TAMOK_HISTORY_FIXTURE"])
    let root = URL(fileURLWithPath: dir)
    let runner = IsolatedHistoryRunner(directory: dir)
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = ZmxSource(
      configuration: .init(zmxPath: runner.binary, supacodePath: nil), runner: runner,
      claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    let host = try await TestHost.start(fixtureCode: "105105")
    do {
      await host.runtime.register([source])
      try String(host.port).write(to: root.appending(path: "port"), atomically: true, encoding: .utf8)
      try await eventually(timeout: .seconds(120)) { FileManager.default.fileExists(atPath: dir + "/complete") }
      #expect(await host.runtime.audit.entries().isEmpty)
      #expect(await host.fixture.recordedWrites.isEmpty)
    } catch {
      await host.stop()
      throw error
    }
    await host.stop()
  }
}

private struct IsolatedHistoryRunner: CommandRunner {
  let directory: String
  let binary = "/Applications/supacode.app/Contents/Resources/zmx/zmx"

  func run(_ request: CommandRequest) async throws -> CommandResult {
    guard request.executable == binary else { return .ok("") }
    guard request.arguments == ["ls"] || request.arguments.starts(with: ["history", "phone-fixture"]) else {
      throw SourceError.notSupported
    }
    var local = request
    local.environment = ["ZMX_DIR": directory]
    return try await ProcessCommandRunner().run(local)
  }
}
