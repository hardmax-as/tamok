#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Deterministic checks for the interactive Rosta latency path: direct screen verification on the open
/// keyboard grant, immediate readability wakeups, and an unblocked `KeeperSource` actor during status polling.
@Suite(.timeLimit(.minutes(5)))
struct KeeperInteractiveLatencyTests {
  private static func serveGrantPeer(
    _ grantPeer: FileHandle,
    clearFrame: Data,
    dialogFrame: Data
  ) async -> (screenReads: Int, typed: Data) {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        var screenReads = 0
        var typed = Data()
        defer { continuation.resume(returning: (screenReads, typed)) }
        // Serve two clear keystrokes (`S` then `I` each), then one screen with a blocking dialog (`S` only).
        for index in 0 ..< 3 {
          var header = [UInt8](repeating: 0, count: 4)
          guard recv(grantPeer.fileDescriptor, &header, 4, Int32(MSG_WAITALL)) == 4,
                header == [1, 0x53, 0, 0] else { return }
          screenReads += 1
          try? grantPeer.write(contentsOf: index < 2 ? clearFrame : dialogFrame)
          if index < 2 {
            var inputHeader = [UInt8](repeating: 0, count: 4)
            guard recv(grantPeer.fileDescriptor, &inputHeader, 4, Int32(MSG_WAITALL)) == 4,
                  inputHeader[0] == 1, inputHeader[1] == 0x49 else { return }
            let length = Int(inputHeader[2]) << 8 | Int(inputHeader[3])
            var payload = [UInt8](repeating: 0, count: length)
            guard recv(grantPeer.fileDescriptor, &payload, length, Int32(MSG_WAITALL)) == length else { return }
            typed.append(contentsOf: payload)
          }
        }
      }
    }
  }

  private func screenFrame(_ text: String) -> Data {
    let payload = Data(text.utf8)
    var length = UInt32(payload.count).bigEndian
    var frame = Data([1, 0x53, 80, 24])
    withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
    frame.append(payload)
    return frame
  }

  private func socketPair() throws -> (FileHandle, FileHandle) {
    var pair = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &pair) == 0)
    try #require(fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0)
    return (
      FileHandle(fileDescriptor: pair[0], closeOnDealloc: true),
      FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
    )
  }

  /// Every interactive keystroke verifies the live screen directly over the already-open keyboard grant
  /// instead of opening a fresh one-shot `S 0 0` connection through `KeeperSource`, and still refuses
  /// input when the live screen shows a permission dialog.
  @Test func interactiveInputChecksScreenOnOpenGrantWithoutExtraConnectionsAndBlocksDialogs() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let sessionDir = root.appending(path: "shell")
    try SecureFile.ensureDirectory(sessionDir)
    let socketPath = sessionDir.appending(path: "keeper.v1")
    let listener = try keeperListener(socketPath)
    let directory = KeeperDirectory(path: root.path)
    let endpoint = try #require(directory.endpoints()["shell"])

    let handle = try #require(directory.connect(endpoint, name: "shell", request: .screen))
    let grantPeer = try acceptKeeperTestPeer(listener)
    try #require(grantPeer.read(upToCount: 4) == Data([1, 0x53, 0, 0]))
    let terminal = KeeperInteractive(
      handle: handle, directory: directory, endpoint: endpoint, name: "shell", notices: true
    )

    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let row = FixtureDemo.auth(source: "fixture", now: Date()).session
    await host.fixture.add(row, screen: "fixture fallback must not be used")
    await host.runtime.registry.refreshAfterWrite(sourceID: "fixture")

    let server = host.runtime.server
    let window = UUID(), connection = UUID()
    let selection = TerminalSelection(window: window, pane: UUID(), session: "fixture:auth", instance: UUID())
    await server.terminalOwners.open(device: "paired", connection: connection, window: window)
    await server.terminalOwners.observe(connection: connection, session: selection.session, enabled: true)
    let lease = try await server.terminalOwners.take(selection, device: "paired")

    let dialog = try Fixture.text("synthetic/screens/codex-approval.txt")
    let replyClear = screenFrame("prompt$ ")
    let replyDialog = screenFrame(dialog)
    let serverDone = Task {
      await Self.serveGrantPeer(grantPeer, clearFrame: replyClear, dialogFrame: replyDialog)
    }

    try await server.terminalTurn(
      lease, input: Data("a".utf8), device: "paired", session: selection.session, terminal: terminal
    )
    try await server.terminalTurn(
      lease, input: Data("b".utf8), device: "paired", session: selection.session, terminal: terminal
    )
    await #expect(throws: WireError.self) {
      try await server.terminalTurn(
        lease, input: Data("\r".utf8), device: "paired", session: selection.session, terminal: terminal
      )
    }
    let observed = await serverDone.value

    // Confirm zero extra one-shot connections arrived on the listener socket.
    var listenPoll = pollfd(fd: listener.fileDescriptor, events: Int16(POLLIN), revents: 0)
    #expect(poll(&listenPoll, 1, 0) == 0)
    #expect(observed.screenReads == 3)
    #expect(observed.typed == Data("ab".utf8))
    #expect(terminal.consumeCheckedGrid() != nil)
    #expect(terminal.consumeCheckedGrid() == nil)
  }

  /// One-shot screen reads and receipt reads use event-driven socket readability (`waitForReadability`)
  /// instead of a fixed 10 ms sleep on EAGAIN: split frames complete cleanly, short deadlines expire
  /// promptly, and task cancellation unwinds immediately without leaking descriptors.
  @Test func oneShotScreenReadAndReceiptWakeOnReadabilityAndCancelPromptly() async throws {
    let payload = Array(screenFrame("ready-fast"))
    let (screenReader, screenPeer) = try socketPair()
    async let snapshot = KeeperScreen.read(screenReader, sessionID: "fast")
    DispatchQueue.global(qos: .userInitiated).async {
      for offset in stride(from: 0, to: payload.count, by: 3) {
        usleep(500)
        let end = min(offset + 3, payload.count)
        try? screenPeer.write(contentsOf: Data(payload[offset ..< end]))
      }
      usleep(500)
      try? screenPeer.close()
    }
    let result = try await snapshot
    #expect(result.vt == "ready-fast")

    // Short deadline on one-shot grid expires promptly via the kqueue timer (no 10 ms polling loop).
    let (quietReader, quietPeer) = try socketPair()
    defer { try? quietPeer.close() }
    let deadlineStart = ContinuousClock.now
    await #expect(throws: KeeperScreen.Invalid.self) {
      _ = try await KeeperScreen.grid(quietReader, oneShot: true, until: .now + .milliseconds(40))
    }
    #expect(deadlineStart.duration(to: .now) < .seconds(2))

    // Cancelling a blocked one-shot read unwinds promptly and returns the descriptor ready for reuse.
    let (cancelReader, cancelPeer) = try socketPair()
    defer { try? cancelPeer.close() }
    let cancelledRead = Task { try await KeeperScreen.read(cancelReader, sessionID: "cancel") }
    try await Task.sleep(for: .milliseconds(20))
    let cancelReadStart = ContinuousClock.now
    cancelledRead.cancel()
    await #expect(throws: CancellationError.self) { _ = try await cancelledRead.value }
    #expect(cancelReadStart.duration(to: .now) < .seconds(2))

    // Split receipt read wakes on readability, and a cancelled receipt returns nil before the 2s deadline.
    let receiptBytes: [UInt8] = [1, 0x47, 0, 0]
    let (receiptReader, receiptPeer) = try socketPair()
    async let receipt = KeeperInput.receipt(receiptReader, length: receiptBytes.count)
    DispatchQueue.global(qos: .userInitiated).async {
      for byte in receiptBytes {
        usleep(500)
        try? receiptPeer.write(contentsOf: Data([byte]))
      }
      try? receiptPeer.close()
    }
    #expect(await receipt == receiptBytes)

    let (quietReceiptReader, quietReceiptPeer) = try socketPair()
    defer { try? quietReceiptPeer.close() }
    let cancelledReceipt = Task { await KeeperInput.receipt(quietReceiptReader) }
    try await Task.sleep(for: .milliseconds(20))
    let cancelReceiptStart = ContinuousClock.now
    cancelledReceipt.cancel()
    #expect(await cancelledReceipt.value == nil)
    #expect(cancelReceiptStart.duration(to: .now) < .seconds(1))
  }

  /// `KeeperSource` must stay responsive to actor calls while `follow()` waits in a long status poll,
  /// and cancelling `follow()` must wake immediately without blocking OS threads.
  @Test func keeperSourceStaysResponsiveWhileStatusWatchPolls() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = root.appending(path: "demo")
    try SecureFile.ensureDirectory(dir)
    let listener = try keeperListener(dir.appending(path: "keeper.v1"))
    let source = KeeperSource(path: root.path, pollTimeoutMilliseconds: 5000)
    let follow = Task { for await _ in source.changes() {} }
    defer { follow.cancel() }

    let watchPeer = try acceptKeeperTestPeer(listener)
    try watchPeer.write(contentsOf: Data("screen-v1\nworking\t\t\t\t\tIdle\n".utf8))
    try await eventually(timeout: .seconds(10)) { await source.discover().first?.id == "demo" }

    // Let `follow()` enter its 5-second quiet status wait, then verify actor calls never block behind it.
    try await Task.sleep(for: .milliseconds(50))
    let probeStart = ContinuousClock.now
    for _ in 0 ..< 5 {
      let roots = await source.processRoots()
      #expect(roots["demo"]?.isEmpty == false)
    }
    let probeElapsed = probeStart.duration(to: .now)
    #expect(probeElapsed < .seconds(3), "actor calls waited behind 5s status poll: \(probeElapsed)")

    // Cancelling `follow()` must also wake the 5-second wait promptly (zero blocked poll(2) threads).
    let cancelStart = ContinuousClock.now
    follow.cancel()
    await follow.value
    let cancelElapsed = cancelStart.duration(to: .now)
    #expect(cancelElapsed < .seconds(2), "follow cancellation waited for 5s poll timeout: \(cancelElapsed)")
  }

  @Test func stripCSIHandlesPlainAnsiMultibyteAndBlocksColoredDialogs() throws {
    let plain = "hello world 東京"
    #expect(TerminalInputCheck.stripCSI(plain) == plain)
    let colored = "\u{1B}[32;1mhello\u{1B}[0m \u{1B}[?25h東京\u{1B}[2K"
    #expect(TerminalInputCheck.stripCSI(colored) == "hello 東京")
    // Incomplete ESC sequence stays intact.
    #expect(TerminalInputCheck.stripCSI("abc\u{1B}[31") == "abc\u{1B}[31")

    let dialog = try Fixture.text("synthetic/screens/codex-approval.txt")
    let coloredDialog = "\u{1B}[1;33m" + dialog + "\u{1B}[0m"
    #expect(throws: TerminalInputCheck.unavailable) {
      try TerminalInputCheck.requireClear(coloredDialog)
    }
  }
}
