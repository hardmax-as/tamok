import Darwin
import Foundation
import SwiftTerm
@testable import TamokWorkspace
import Testing

/// A real keeper redraws SwiftTerm's screen after a resize. Point `TAMOK_TEST_KEEPER` at a keeper built by
/// `prototypes/keeper-m0/build.sh zig`; without it these tests are skipped.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct LocalRostaRepaintTests {
  private nonisolated static let keeper = ProcessInfo.processInfo.environment["TAMOK_TEST_KEEPER"]
  private static let rows = 30

  /// Draws every row in full and in many colours, or only from the third column on, as a program does that redraws
  /// what it changed.
  private static let program = #"""
  import os, sys
  def full(c, r):
      return "".join(f"\x1b[{y};1H" + "".join(f"\x1b[38;2;{x};{y};200m{chr(97 + y % 26) * 2}" for x in range(c // 2))
                     for y in range(r - 1, 0, -1)) + "\x1b[0m"
  def part(c, r):
      return "".join(f"\x1b[{y};3Hrow {y}\x1b[K" for y in range(1, r))
  print("\x1b[?1049h", end="")
  for step, line in enumerate(sys.stdin):
      c, r = os.get_terminal_size()
      print({"full": full, "part": part}[line.strip()](c, r) + f"\x1b[{r};3Hstep-{step}-{c}\x1b[K", end="", flush=True)
  """#

  private final class Emulator: TerminalDelegate {
    private(set) lazy var terminal = Terminal(
      delegate: self, options: TerminalOptions(cols: columns, rows: LocalRostaRepaintTests.rows)
    )
    private let columns: Int
    /// What the view could draw after each piece of output: SwiftTerm keeps its last frame during an update.
    var frames: [[String]] = []
    var pieces = 0

    init(columns: Int) {
      self.columns = columns
    }

    nonisolated func send(source _: Terminal, data _: ArraySlice<UInt8>) {}

    /// The rows as they look. SwiftTerm gives a cell nothing was written to as NUL, which is a blank too, and a row
    /// that became narrower keeps its hidden cells, which show again when the terminal becomes wider.
    var screen: [String] {
      (0 ..< terminal.rows).map { row in
        var text = (terminal.getLine(row: row)?.translateToString(endCol: terminal.cols) ?? "").replacing(
          "\0",
          with: " "
        )
        text.removeLast(text.reversed().prefix { $0 == " " }.count)
        return text
      }
    }

    func show(_ bytes: [UInt8]) {
      terminal.feed(byteArray: bytes)
      pieces += 1
      if !terminal.synchronizedOutputActive {
        frames.append(screen)
      }
    }
  }

  private func eventually(_ condition: () throws -> Bool) async rethrows -> Bool {
    let deadline = ContinuousClock.now + Readiness.deadline
    while try !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return try condition()
  }

  /// The session's screen as a new SwiftTerm of the same size shows it.
  private func grid(_ socketPath: String, columns: Int) throws -> [String] {
    let descriptor = try #require(LocalRostaTransport.openUnixSocket(path: socketPath))
    defer { close(descriptor) }
    #expect(LocalRostaTransport.writeNonblocking(fd: descriptor, bytes: [1, 0x53, 0, 0], offset: 0) == 4)
    var reply: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 65536)
    var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    while poll(&ready, 1, 5000) == 1 {
      let count = read(descriptor, &buffer, buffer.count)
      guard count > 0 else { break }
      reply += buffer[0 ..< count]
    }
    try #require(reply.count > 8)
    let fresh = Emulator(columns: columns)
    fresh.show(Array(reply[8...]))
    return fresh.screen
  }

  private func startKeeper(in root: URL) throws -> Process {
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    try Data(Self.program.utf8).write(to: root.appending(path: "draw.py"))
    let keeper = Process()
    keeper.executableURL = try URL(filePath: #require(Self.keeper))
    keeper.arguments = ["--shell"]
    keeper.currentDirectoryURL = root
    keeper.environment = [:]
    try keeper.run()
    return keeper
  }

  @Test(.enabled(if: keeper != nil))
  func swiftTermShowsTheKeepersGridAfterOutputCrossedAResize() async throws {
    let root = URL(filePath: "/private/tmp/rosta-rp-" + String(UUID().uuidString.prefix(8)))
    defer { try? FileManager.default.removeItem(at: root) }
    let keeper = try startKeeper(in: root)
    defer {
      keeper.terminate()
      keeper.waitUntilExit()
    }
    let path = root.appending(path: "keeper.v1").path
    try #require(await eventually { SocketIdentity(path) != nil })

    let emulator = Emulator(columns: 100)
    var ended = false
    let transport = try LocalRostaTransport(
      socketPath: path,
      expectedIdentity: #require(SocketIdentity(path) as SocketIdentity?),
      onOutput: { emulator.show($0) },
      onRefused: { ended = true },
      onDisconnect: { _ in ended = true }
    )
    defer { transport.close() }
    transport.start(columns: 100, rows: Self.rows)
    try #require(await eventually { emulator.screen.contains { $0.hasPrefix("rosta$") } })
    transport.send(Array("stty -echo; python3 draw.py\r".utf8))
    transport.send(Array("full\r".utf8))
    try #require(await eventually { emulator.screen.last == "  step-0-100" })

    var step = 1
    for (old, new) in [(100, 80), (80, 100)] {
      // The terminal has its new size when the lines drawn for the old one arrive.
      emulator.terminal.resize(cols: new, rows: Self.rows)
      transport.send(Array("full\r".utf8))
      try #require(await eventually { emulator.screen.contains { $0.contains("step-\(step)-\(old)") } })

      // Only the repaint arrives now, in more than one piece. No piece may leave a half-drawn screen to show.
      emulator.frames = []
      emulator.pieces = 0
      transport.resize(columns: new, rows: Self.rows)
      try #require(await eventually { try emulator.pieces > 1 && emulator.screen == grid(path, columns: new) })
      #expect(emulator.pieces > 1 && !emulator.frames.isEmpty)
      #expect(emulator.frames.allSatisfy { !$0.contains("") })

      // A program that redraws only what it changed leaves whatever else is on the screen.
      transport.send(Array("part\r".utf8))
      try #require(await eventually { emulator.screen.last == "  step-\(step + 1)-\(new)" })
      let expected = try grid(path, columns: new)
      #expect(emulator.screen == expected)
      step += 2
    }
    #expect(!ended)
  }
}
