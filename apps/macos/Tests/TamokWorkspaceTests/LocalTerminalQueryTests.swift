import AppKit
import Foundation
@testable import TamokWorkspace
import Testing

/// Terminal queries from a local terminal's program (TAM-192, decided by Jakob on 6 December 2026).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalTerminalQueryTests {
  private static let esc = "\u{1B}"

  @Test func onlyEmulatorRepliesPass() {
    let allowed = [
      "\(Self.esc)[?65;1;9c", "\(Self.esc)[>0;276;0c", "\(Self.esc)[0n", "\(Self.esc)[12;40R",
      "\(Self.esc)[?12;40;1R", "\(Self.esc)[?2004;2$y", "\(Self.esc)[?0u", "\(Self.esc)[8;40;120t",
      "\(Self.esc)]11;rgb:1e1e/1e1e/1e1e\(Self.esc)\\", "\(Self.esc)]4;1;rgb:cd/00/00\u{07}",
      "\(Self.esc)P>|SwiftTerm(1.99.5)\(Self.esc)\\", "\(Self.esc)P1+r544e=787465726d\(Self.esc)\\",
      "\(Self.esc)P1$r0;1m\(Self.esc)\\",
    ]
    for reply in allowed {
      #expect(LocalTerminalReplies.isEmulatorReply(Data(reply.utf8)), "\(reply.debugDescription)")
    }
    let refused = [
      // Title reports, even blank ones, and a title that carries a command.
      "\(Self.esc)]l\(Self.esc)\\", "\(Self.esc)]L\(Self.esc)\\", "\(Self.esc)]lrm -rf ~\r\(Self.esc)\\",
      // A clipboard read, the screen checksum, the capability report and a mouse report.
      "\(Self.esc)]52;c;c2VjcmV0\(Self.esc)\\", "\(Self.esc)P1!~1A2B\(Self.esc)\\",
      "\(Self.esc)]1337;Capabilities=T\(Self.esc)\\", "\(Self.esc)[<0;3;4M",
      // A known form with text appended, an 8-bit CSI, a non-ASCII byte and an embedded newline.
      "\(Self.esc)[0nls\r", "\u{9B}0n", "\(Self.esc)[0n\u{E9}", "\(Self.esc)P>|name\nls\(Self.esc)\\",
    ]
    for reply in refused {
      #expect(!LocalTerminalReplies.isEmulatorReply(Data(reply.utf8)), "\(reply.debugDescription)")
    }
  }

  @Test func repliesToOneOutputChunkAreCappedToWholeReplies() {
    let reply = Data("\(Self.esc)[12;40R".utf8)
    let bytes = LocalTerminalReplies.allowed(Array(repeating: reply, count: 500))
    #expect(bytes.count <= LocalTerminalReplies.maxBytesPerOutput)
    #expect(bytes.count == LocalTerminalReplies.maxBytesPerOutput / reply.count * reply.count)
    let title = Data("\(Self.esc)]l\(Self.esc)\\".utf8)
    #expect(LocalTerminalReplies.allowed([title, reply, title]) == reply)
  }

  /// A real PTY: the child puts its terminal in raw mode, writes queries and records every byte it gets back.
  @Test(arguments: [true, false])
  func theAttachedViewAnswersLiveQueriesWithEmulatorRepliesOnly(answers: Bool) async throws {
    let queries = [
      "\\033[c", "\\033[>c", "\\033[6n", "\\033]11;?\\033\\\\", "\\033[21t", "\\033[20t",
      "\\033]52;c;?\\007", "\\033[?u",
    ].joined()
    let got = try await run(answers: answers, script: "printf '\(queries)'")
    guard answers else {
      #expect(got.isEmpty)
      return
    }
    let text = try #require(String(bytes: got, encoding: .ascii))
    #expect(text.contains(#/\x1B\[\?[\d;]*c/#), "primary device attributes")
    #expect(text.contains(#/\x1B\[>[\d;]*c/#), "secondary device attributes")
    #expect(text.contains(#/\x1B\[\d+;\d+R/#), "cursor position")
    #expect(text.contains("\(Self.esc)]11;rgb:"), "background colour")
    #expect(!text.contains("\(Self.esc)]l") && !text.contains("\(Self.esc)]L"), "no title report")
    #expect(!text.contains("52;"), "no clipboard")
    #expect(got.count <= LocalTerminalReplies.maxBytesPerOutput)
  }

  /// The limits apply while SwiftTerm produces replies: a chunk of 4,000 queries leaves at most 1 KiB of whole,
  /// allowed replies in the renderer, and a refused reply is never kept.
  @Test func theRendererKeepsAtMostTheCapWhileReplying() {
    let renderer = LocalTerminal().localRenderer
    let flood = Array((String(repeating: "\(Self.esc)[6n", count: 4000) + "\(Self.esc)[21t").utf8)
    let kept = renderer.showOutput(flood[...])
    #expect(!kept.isEmpty && kept.allSatisfy(LocalTerminalReplies.isEmulatorReply))
    #expect(kept.reduce(0) { $0 + $1.count } <= LocalTerminalReplies.maxBytesPerOutput)
    #expect(kept.count < 200)
    // The next chunk starts with a fresh budget.
    #expect(renderer.showOutput(Array("\(Self.esc)[6n".utf8)[...]).count == 1)
    #expect(renderer.showOutput(Array("\(Self.esc)[21t".utf8)[...]).isEmpty, "a title report is never kept")
  }

  @Test func aFloodOfQueriesInOneChunkGetsCappedReplies() async throws {
    let flood = Array(String(repeating: "\(Self.esc)[6n", count: 400).utf8)
    let got = try await run(answers: true, script: ":") { $0.dataReceived(slice: flood[...]) }
    #expect(!got.isEmpty && got.count <= LocalTerminalReplies.maxBytesPerOutput)
    #expect(got.last == UInt8(ascii: "R"), "whole replies only")
  }

  /// Starts `/bin/sh` in a LocalTerminal with its terminal raw, runs `script`, then `inject`, and returns every byte
  /// the child read back. The child keeps reading until the test has seen everything it wrote parsed, so a busy main
  /// thread cannot end the read early.
  private func run(
    answers: Bool, script: String, inject: (LocalTerminal) -> Void = { _ in }
  ) async throws -> Data {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: "tamok-queries-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let view = LocalTerminal()
    defer { view.terminate() }
    view.answersQueries = { answers }
    let read = "dd bs=4096 count=1 2>/dev/null >> got"
    let child = "stty raw -echo min 0 time 1; \(script); printf 'QUERIES-SENT'; : > got; touch ready; " +
      "while [ ! -e stop ]; do \(read); done; \(read); touch done"
    view.startProcess(
      executable: "/bin/sh", args: ["-c", child], environment: ["PATH=/usr/bin:/bin", "TERM=xterm-256color"],
      currentDirectory: folder.path
    )
    // Replies to a chunk go out while it is parsed, before its text shows.
    try await waitFor(seconds: 30) {
      FileManager.default.fileExists(atPath: folder.appending(path: "ready").path)
        && view.renderer.visibleRowsText(0 ..< view.renderer.terminalDimensions.rows)
        .contains { $0.contains("QUERIES-SENT") }
    }
    inject(view)
    FileManager.default.createFile(atPath: folder.appending(path: "stop").path, contents: nil)
    try await waitFor(seconds: 30) { FileManager.default.fileExists(atPath: folder.appending(path: "done").path) }
    return try Data(contentsOf: folder.appending(path: "got"))
  }

  private func waitFor(seconds: Int = 15, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !condition() {
      try #require(ContinuousClock.now < deadline, "timed out")
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
