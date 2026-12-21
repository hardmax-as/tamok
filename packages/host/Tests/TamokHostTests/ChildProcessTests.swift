import Foundation
@testable import TamokHost
import Testing

/// `ChildProcess` waits for a child without `waitUntilExit()` and ends a child that outlives its deadline.
@Suite(.timeLimit(.minutes(1)))
struct ChildProcessTests {
  @Test func returnsTheStatusOfANormalExit() async throws {
    let child = try launch("/bin/sh", ["-c", "exit 0"])
    #expect(try await child.exitStatus(timeout: .seconds(10)) == 0)
  }

  @Test func returnsTheStatusOfANonZeroExit() async throws {
    let child = try launch("/bin/sh", ["-c", "exit 3"])
    #expect(try await child.exitStatus(timeout: .seconds(10)) == 3)
  }

  /// The exit was recorded at launch: a wait that begins after Foundation reaped the child returns at once.
  @Test func returnsAtOnceForAChildReapedBeforeTheWaitBegins() async throws {
    let child = try launch("/bin/sh", ["-c", "exit 7"])
    try await eventually(timeout: .seconds(10)) { !child.process.isRunning }
    let start = ContinuousClock.now
    #expect(try await child.exitStatus(timeout: .seconds(10)) == 7)
    #expect(ContinuousClock.now - start < .seconds(2))
  }

  /// The deadline passes, SIGTERM is ignored, SIGKILL ends the child, and the wait reports the timeout.
  @Test func killsAChildThatIgnoresSIGTERM() async throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let ready = directory.url.appending(path: "ready")
    let input = Pipe()
    defer { try? input.fileHandleForWriting.close() }
    // `read` is a shell builtin, so killing the shell leaves no child process behind.
    let child = try launch("/bin/sh", ["-c", #"trap '' TERM; : > "$1"; read line"#, "sh", ready.path], input: input)
    let process = child.process
    defer { killIfRunning(process) }
    try await eventually(timeout: .seconds(10)) { FileManager.default.fileExists(atPath: ready.path) }

    let start = ContinuousClock.now
    await #expect(throws: CommandRunnerError.timedOut("sh")) {
      try await child.exitStatus(timeout: .milliseconds(300))
    }
    let elapsed = ContinuousClock.now - start
    #expect(elapsed >= .milliseconds(300) + ChildProcess.signalGrace, "SIGTERM got its grace before SIGKILL")
    #expect(elapsed < .seconds(10))
    #expect(!process.isRunning)
    #expect(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
  }

  @Test func stopsAChildThatOutlivesItsDeadline() async throws {
    let child = try launch("/bin/sleep", ["30"])
    let process = child.process
    defer { killIfRunning(process) }
    await #expect(throws: CommandRunnerError.timedOut("sleep")) {
      try await child.exitStatus(timeout: .milliseconds(200))
    }
    #expect(!process.isRunning)
    #expect(process.terminationReason == .uncaughtSignal)
    #if os(macOS)
      // On Linux a child launched from a dispatch thread inherits that thread's blocked signals, SIGTERM among them,
      // so only the SIGKILL step ends it there.
      #expect(process.terminationStatus == SIGTERM)
    #endif
  }

  private func launch(_ executable: String, _ arguments: [String], input: Pipe? = nil) throws -> ChildProcess {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let input {
      process.standardInput = input
    }
    return try ChildProcess.launch(process)
  }

  /// Cleanup when an expectation failed; never waits, so a failure cannot hang the run.
  private func killIfRunning(_ process: Process) {
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
    }
  }
}
