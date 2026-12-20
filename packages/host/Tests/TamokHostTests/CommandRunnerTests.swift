import Foundation
import Synchronization
@testable import TamokHost
import Testing

/// The real runner, exercised only with harmless system binaries.
@Suite(.timeLimit(.minutes(5)))
struct CommandRunnerTests {
  let runner = ProcessCommandRunner()

  @Test func capturesOutputStatusAndStdin() async throws {
    let echo = try await runner.run(CommandRequest("/bin/echo", ["hello", "world"]))
    #expect(echo.status == 0)
    #expect(echo.stdoutString == "hello world\n")
    let cat = try await runner.run(CommandRequest("/bin/cat", [], stdin: Data("from stdin".utf8)))
    #expect(cat.stdoutString == "from stdin")
    let failing = try await runner.run(CommandRequest("/usr/bin/false", []))
    #expect(failing.status == 1)
  }

  @Test func capsOutput() async throws {
    let request = CommandRequest("/bin/dd", ["if=/dev/zero", "bs=1000", "count=50"], maxOutputBytes: 1000)
    let result = try await runner.run(request)
    #expect(result.stdout.count == 1000)
    #expect(result.truncated)
    #expect(result.status == 0)
  }

  #if os(macOS)
    /// The child exits while a background process it started still holds stdout. The runner stops waiting after its
    /// drain limit and returns what it read, a prefix of the output, so the result is marked truncated (TAM-208): a
    /// screen capture cut this way may lack a dialog at its bottom.
    @Test func outputStillOpenAtTheDrainLimitIsTruncated() async throws {
      let request = CommandRequest(
        "/bin/sh", ["-c", "printf 'top of the screen\\n'; (/bin/sleep 5; printf 'dialog\\n') &"], timeout: .seconds(10)
      )
      let start = ContinuousClock.now
      let result = try await runner.run(request)
      #expect(ContinuousClock.now - start < .seconds(5), "returned at the drain limit, before the late output")
      #expect(result.status == 0 && result.stdoutString == "top of the screen\n")
      #expect(result.truncated)
      // Output that ends with the child is complete.
      #expect(try await !runner.run(CommandRequest("/bin/sh", ["-c", "printf 'whole screen\\n'"])).truncated)
    }
  #else
    @Test func outputThatEndsWithChildIsNotTruncated() async throws {
      #expect(try await !runner.run(CommandRequest("/bin/sh", ["-c", "printf 'whole screen\\n'"])).truncated)
    }
  #endif

  /// The drain-limit snapshot races the pipe's last chunk and its EOF (TAM-208). Both arrive while the snapshot is
  /// being taken: the snapshot must hold either neither (a prefix, so truncated) or both, never the earlier bytes
  /// with EOF.
  @Test func aLastChunkAndEOFArrivingDuringTheSnapshotNeverMakeAPrefixComplete() {
    let started = Mutex(false)
    let delivered = DispatchSemaphore(value: 0)
    let box = Mutex<CappedBuffer?>(nil)
    let buffer = CappedBuffer(limit: 1024) {
      guard started.withLock({ first in defer { first = true }
        return !first
      }) else { return }
      DispatchQueue.global().async {
        let buffer = box.withLock { $0 }
        buffer?.append(Data("dialog\n".utf8))
        buffer?.markEnded()
        delivered.signal()
      }
      // Hold the snapshot open while the last chunk and EOF try to land.
      Thread.sleep(forTimeInterval: 0.05)
    }
    box.withLock { $0 = buffer }
    buffer.append(Data("top of the screen\n".utf8))
    let during = buffer.snapshot()
    #expect(during == CappedBuffer.Snapshot(data: Data("top of the screen\n".utf8), truncated: false, ended: false))
    #expect(CommandResult(status: 0, stdout: during, stderr: CappedBuffer.Snapshot(ended: true)).truncated)
    #expect(delivered.wait(timeout: .now() + 5) == .success)
    let after = buffer.snapshot()
    #expect(after.ended && after.data == Data("top of the screen\ndialog\n".utf8))
    #expect(!CommandResult(status: 0, stdout: after, stderr: CappedBuffer.Snapshot(ended: true)).truncated)
  }

  @Test func timesOut() async {
    await #expect(throws: CommandRunnerError.timedOut("sleep")) {
      try await runner.run(CommandRequest("/bin/sleep", ["5"], timeout: .milliseconds(200)))
    }
  }

  @Test func reportsLaunchFailure() async {
    await #expect(throws: CommandRunnerError.launchFailed("does-not-exist")) {
      try await runner.run(CommandRequest("/nonexistent/does-not-exist", []))
    }
  }

  @Test func passesEnvironment() async throws {
    let result = try await runner.run(CommandRequest("/usr/bin/env", [], environment: ["TAMOK_TEST_VAR": "x1"]))
    #expect(result.stdoutString.contains("TAMOK_TEST_VAR=x1"))
  }

  @Test func aCompleteEnvironmentInheritsNothingFromTheHost() async throws {
    let request = CommandRequest(
      "/usr/bin/env", [], environment: ["TAMOK_ONLY": "1"], inheritsEnvironment: false
    )
    let lines = try await runner.run(request).stdoutString.split(separator: "\n").map(String.init)
    #expect(lines == ["TAMOK_ONLY=1"])
  }

  /// A child that never reads its input, with more input than a pipe holds: the timeout still covers the
  /// write, and the command runs once.
  @Test func theTimeoutCoversAStdinWriteTheChildNeverReads() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let launches = directory.appending(path: "launches").path
    let request = CommandRequest(
      "/bin/sh", ["-c", "echo started >> \"$1\"; exec /bin/sleep 10", "sh", launches],
      stdin: Data(count: 4 * 1024 * 1024),
      timeout: .milliseconds(500)
    )
    let started = ContinuousClock.now
    await #expect(throws: CommandRunnerError.timedOut("sh")) {
      try await runner.run(request)
    }
    #expect(ContinuousClock.now - started < .seconds(4), "the worker returns within the timeout and its grace")
    #expect(try String(contentsOfFile: launches, encoding: .utf8) == "started\n", "no automatic replay")
  }

  /// TAM-159: a running child holds no dispatch thread. More children than the width-limited dispatch pool
  /// has threads must leave that pool free, or everything else queued on it waits for them to exit.
  @Test func runningChildrenLeaveTheDispatchPoolFree() async throws {
    #if os(macOS)
      var limit: Int32 = 0
      var size = MemoryLayout<Int32>.size
      try #require(sysctlbyname("kern.wq_max_constrained_threads", &limit, &size, nil, 0) == 0)
      let childCount = Int(limit) + 8
    #else
      let childCount = max(ProcessInfo.processInfo.activeProcessorCount * 2, 16)
    #endif
    let children = (0 ..< childCount).map { _ in
      Task { try await runner.run(CommandRequest("/bin/sleep", ["2"], timeout: .seconds(30))) }
    }
    try await Task.sleep(for: .milliseconds(500))
    let start = ContinuousClock.now
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async { continuation.resume() }
    }
    let waited = ContinuousClock.now - start
    for child in children {
      #expect(try await child.value.status == 0)
    }
    #expect(waited < .seconds(1), "a dispatch block waited \(waited) behind running children")
  }

  @Test func aChildThatClosesItsInputEndsTheWriteWithoutASignal() async throws {
    let result = try await runner.run(CommandRequest(
      "/bin/sh", ["-c", "exec 0<&-; echo done"], stdin: Data(count: 1024 * 1024), timeout: .seconds(5)
    ))
    #expect(result.status == 0 && result.stdoutString == "done\n")
  }
}
