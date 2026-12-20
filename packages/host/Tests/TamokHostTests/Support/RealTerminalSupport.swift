import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Shared pieces of the opt-in integration tests that drive a real multiplexer or terminal (`TAMOK_*_IT=1`).
/// Each test starts its own throwaway instance in a temp directory and stops it again; none of them touches
/// the user's own sessions.
enum RealTerminal {
  /// A scratch directory under `/tmp` (short paths: Unix socket paths are limited to 104 bytes).
  static func scratch(_ tool: String) throws -> String {
    let dir = "/tmp/tamok-\(tool)-it-\(getpid())-\(UInt32.random(in: 0 ... 99999))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }

  /// A program that records every byte it reads to `output`: raw tty (no echo, no signals, no line editing,
  /// no XON/XOFF), with bracketed paste turned on like an agent TUI. What lands in the file is exactly what
  /// the terminal delivered for each write, so it can be compared with `CanonicalKeys`.
  static func recorder(in dir: String) throws -> (script: String, output: String) {
    let script = dir + "/recorder.sh"
    let output = dir + "/received.bin"
    let body = """
    #!/bin/sh
    stty raw -echo -iexten
    printf '\\033[?2004h'
    : > "$1.ready"
    exec cat > "$1"

    """
    try body.write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    FileManager.default.createFile(atPath: output, contents: Data())
    return (script, output)
  }

  static func received(_ output: String) -> String {
    lossyUTF8((try? Data(contentsOf: URL(fileURLWithPath: output))) ?? Data())
  }

  /// Sends the conformance text, a paste and every key of the keys sheet into the recorder's session, and
  /// checks after each write that the program read exactly the canonical bytes (same oracle as the suite).
  static func checkWrites(_ source: any SessionSource, sessionID: String, output: String) async throws {
    // The recorder marks when its tty is raw; a login shell with the user's profile can take seconds.
    try await eventually(timeout: .seconds(20)) { FileManager.default.fileExists(atPath: output + ".ready") }
    try await Task.sleep(for: .milliseconds(100))
    var expected = CanonicalKeys.bracketed(AdapterConformanceTests.pasteClean) + "\r"
    try await source.send(text: AdapterConformanceTests.pasteText, sessionID: sessionID)
    try await waitFor(expected, in: output, after: "send")
    expected += CanonicalKeys.bracketed("x\ny ✳")
    try await source.paste(text: "x\ny ✳", sessionID: sessionID)
    try await waitFor(expected, in: output, after: "paste")
    for key in TerminalKey.allCases {
      try await source.send(key: key, sessionID: sessionID)
      expected += CanonicalKeys.bytes(key)
      try await waitFor(expected, in: output, after: key.rawValue)
    }
  }

  private static func waitFor(_ expected: String, in output: String, after step: String) async throws {
    do {
      try await eventually(timeout: .seconds(5)) { received(output) == expected }
    } catch {
      let got = received(output)
      Issue.record("after \(step): expected \(expected.debugDescription), got \(got.debugDescription)")
      throw error
    }
  }

  /// Discovers until the source lists at least one session (a fresh instance needs a moment).
  static func sessions(_ source: any SessionSource, timeout: Duration = .seconds(10)) async throws -> [SessionSummary] {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      let sessions = try await source.discover()
      if !sessions.isEmpty {
        return sessions
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw TimeoutError()
  }

  /// Runs a tool and waits for it, for setup and teardown only (never through the adapter under test).
  @discardableResult
  static func run(
    _ executable: String, _ arguments: [String], environment: [String: String] = [:], timeout: Duration = .seconds(10)
  ) async throws -> CommandResult {
    try await ProcessCommandRunner().run(
      CommandRequest(executable, arguments, timeout: timeout, environment: environment)
    )
  }

  /// Empty Claude Code and Codex homes, so the enrichers find no agent state.
  static func emptyEnrichers(dir: String, runner: any CommandRunner) -> (ClaudeCodeEnricher, CodexEnricher) {
    let empty = URL(fileURLWithPath: dir).appending(path: "agents")
    return (
      ClaudeCodeEnricher(configuration: .init(baseDirectory: empty, claudeExecutable: nil), runner: runner),
      CodexEnricher(configuration: .init(baseDirectory: empty))
    )
  }
}
