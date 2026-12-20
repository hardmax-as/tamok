import Foundation
import Synchronization

/// Output of one external command. `stdout`/`stderr` are capped at the caller's `maxOutputBytes`;
/// `truncated` says whether anything was dropped.
public struct CommandResult: Equatable, Sendable {
  public var status: Int32
  public var stdout: Data
  public var stderr: Data
  public var truncated: Bool

  public init(status: Int32, stdout: Data, stderr: Data = Data(), truncated: Bool = false) {
    self.status = status
    self.stdout = stdout
    self.stderr = stderr
    self.truncated = truncated
  }

  /// Convenience for fakes: a successful result with UTF-8 stdout.
  public static func ok(_ stdout: String) -> CommandResult {
    CommandResult(status: 0, stdout: Data(stdout.utf8))
  }

  public var stdoutString: String {
    lossyUTF8(stdout)
  }
}

public enum CommandRunnerError: Error, Equatable, Sendable {
  case launchFailed(String)
  case timedOut(String)
}

/// One request to run an external program. Arguments are passed as an argv array (never through a
/// shell), so session data in arguments cannot be interpreted.
public struct CommandRequest: Equatable, Sendable {
  public var executable: String
  public var arguments: [String]
  public var stdin: Data?
  public var timeout: Duration
  public var maxOutputBytes: Int
  /// Extra environment variables merged over the host's environment, or with `inheritsEnvironment` false,
  /// the child's complete environment.
  public var environment: [String: String]
  /// False: the child gets exactly `environment` and nothing from the host's own.
  public var inheritsEnvironment: Bool
  /// Working directory for the child; nil keeps the host's.
  public var currentDirectory: String?

  public init(
    _ executable: String,
    _ arguments: [String],
    stdin: Data? = nil,
    timeout: Duration = .seconds(5),
    maxOutputBytes: Int = 4 * 1024 * 1024,
    environment: [String: String] = [:],
    inheritsEnvironment: Bool = true,
    currentDirectory: String? = nil
  ) {
    self.executable = executable
    self.arguments = arguments
    self.stdin = stdin
    self.timeout = timeout
    self.maxOutputBytes = maxOutputBytes
    self.environment = environment
    self.inheritsEnvironment = inheritsEnvironment
    self.currentDirectory = currentDirectory
  }
}

/// Runs external commands (zmx, ps, lsof, git, claude, herdr). Adapters depend on this protocol so
/// tests can use `FakeCommandRunner` and never touch real sessions.
public protocol CommandRunner: Sendable {
  func run(_ request: CommandRequest) async throws -> CommandResult
}

/// `CommandRunner` on Foundation `Process`, with a timeout (SIGTERM, then SIGKILL) and output caps. The timeout
/// is one deadline from launch that also covers writing stdin, so a child that stops reading its input cannot
/// hold the worker past it.
///
/// No thread waits while the child runs (TAM-159): the exit, both pipes' EOF and the deadlines arrive as
/// callbacks. Only a child with stdin occupies a dispatch thread, for the write, and never past the deadline.
public struct ProcessCommandRunner: CommandRunner {
  public init() {}

  public func run(_ request: CommandRequest) async throws -> CommandResult {
    try await withCheckedThrowingContinuation { continuation in
      let run = ProcessRun(request) { continuation.resume(with: $0) }
      // posix_spawn is a system call that a loaded machine can stretch; keep it off the cooperative pool.
      DispatchQueue.global(qos: .userInitiated).async { run.start() }
    }
  }
}

/// One child process from launch to its result. Every step is a callback; `complete` runs once. While the child
/// runs, its termination handler and pipe callbacks keep this object alive; the timers only hold it weakly.
private final class ProcessRun: Sendable {
  private enum Phase {
    case running
    /// The deadline passed: SIGTERM was sent and the result is `timedOut` once the child is gone.
    case timingOut
    case done
  }

  private struct State {
    var phase = Phase.running
    var exited = false
    var openPipes = 2
  }

  /// How long an exited child's pipes may stay open (a grandchild can hold them) before the result is returned.
  private static let drainLimit = DispatchTimeInterval.milliseconds(500)
  /// How long SIGTERM, and then SIGKILL, get before the timeout is reported.
  private static let signalGrace = DispatchTimeInterval.seconds(1)

  private let request: CommandRequest
  private let name: String
  private let process = Process()
  private let out: PipeCollector
  private let err: PipeCollector
  private let state = Mutex(State())
  // Serial queues get a thread even when the width-limited dispatch pool is busy.
  private let timers = DispatchQueue(label: "tamok.command.timers", qos: .userInitiated)
  private let finished: @Sendable (Result<CommandResult, any Error>) -> Void

  init(_ request: CommandRequest, finished: @escaping @Sendable (Result<CommandResult, any Error>) -> Void) {
    self.request = request
    self.finished = finished
    name = (request.executable as NSString).lastPathComponent
    out = PipeCollector(limit: request.maxOutputBytes)
    err = PipeCollector(limit: min(request.maxOutputBytes, 64 * 1024))
  }

  func start() {
    process.executableURL = URL(fileURLWithPath: request.executable)
    process.arguments = request.arguments
    if let directory = request.currentDirectory {
      process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
    }
    if !request.inheritsEnvironment {
      process.environment = request.environment
    } else if !request.environment.isEmpty {
      process.environment = ProcessInfo.processInfo.environment.merging(request.environment) { _, new in new }
    }
    let inPipe: Pipe? = request.stdin == nil ? nil : Pipe()
    process.standardInput = inPipe ?? FileHandle.nullDevice
    process.standardOutput = out.pipe
    process.standardError = err.pipe
    process.terminationHandler = { [self] _ in childExited() }
    out.onEnd = { [self] in pipeEnded() }
    err.onEnd = { [self] in pipeEnded() }

    do {
      try process.run()
    } catch {
      complete(.failure(CommandRunnerError.launchFailed(name)))
      return
    }
    let deadline = ContinuousClock.now + request.timeout
    if let inPipe, let data = request.stdin {
      // Past the deadline the child is timed out below; its input is never written again.
      DispatchQueue.global(qos: .userInitiated).async {
        _ = StdinWriter.write(data, to: inPipe.fileHandleForWriting, until: deadline)
      }
    }
    timers.asyncAfter(deadline: .now() + Self.interval(request.timeout)) { [weak self] in self?.deadlinePassed() }
  }

  private func childExited() {
    let next: Phase = state.withLock { state in
      state.exited = true
      return state.phase
    }
    switch next {
    case .running:
      if state.withLock({ $0.openPipes == 0 }) {
        completeWithOutput()
      } else {
        timers.asyncAfter(deadline: .now() + Self.drainLimit) { [weak self] in self?.completeWithOutput() }
      }
    case .timingOut:
      complete(.failure(CommandRunnerError.timedOut(name)))
    case .done:
      break
    }
  }

  private func pipeEnded() {
    let drained = state.withLock { state in
      state.openPipes -= 1
      return state.openPipes == 0 && state.exited && state.phase == .running
    }
    if drained {
      completeWithOutput()
    }
  }

  private func deadlinePassed() {
    let timesOut = state.withLock { state in
      // An exited child is only draining its pipes, which has its own limit.
      guard state.phase == .running, !state.exited else { return false }
      state.phase = .timingOut
      return true
    }
    guard timesOut else { return }
    process.terminate()
    timers.asyncAfter(deadline: .now() + Self.signalGrace) { [weak self] in
      guard let self, state.withLock({ $0.phase == .timingOut }) else { return }
      kill(process.processIdentifier, SIGKILL)
      timers.asyncAfter(deadline: .now() + Self.signalGrace) { [weak self] in
        guard let self else { return }
        complete(.failure(CommandRunnerError.timedOut(name)))
      }
    }
  }

  /// After the drain limit, stdout may still be open: a grandchild holds it, or the rest is unread. What was read is
  /// then only a prefix, so the result counts as truncated, as for output past the byte cap. Each pipe's bytes,
  /// overflow and EOF come from one snapshot, so a last chunk and EOF arriving meanwhile cannot make an earlier,
  /// shorter copy look complete.
  private func completeWithOutput() {
    guard state.withLock({ $0.phase == .running }) else { return }
    complete(.success(CommandResult(
      status: process.terminationStatus, stdout: out.buffer.snapshot(), stderr: err.buffer.snapshot()
    )))
  }

  private func complete(_ result: Result<CommandResult, any Error>) {
    let first = state.withLock { state in
      guard state.phase != .done else { return false }
      state.phase = .done
      return true
    }
    guard first else { return }
    // The termination handler and both pipe callbacks hold this run; dropping them ends its lifetime.
    process.terminationHandler = nil
    out.stop()
    err.stop()
    finished(result)
  }

  private static func interval(_ duration: Duration) -> DispatchTimeInterval {
    let parts = duration.components
    return .nanoseconds(Int(parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000))
  }
}

/// Writes a child's stdin without blocking past a deadline: non-blocking writes, waiting for room with `poll`.
enum StdinWriter {
  /// Writes `data` and closes `handle`. False when the deadline passed before everything was written. A child
  /// that closed its input ends the write early (no SIGPIPE).
  static func write(_ data: Data, to handle: FileHandle, until deadline: ContinuousClock.Instant) -> Bool {
    let descriptor = handle.fileDescriptor
    defer { try? handle.close() }
    #if canImport(Darwin)
      _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
    #else
      PlatformProcess.ignoreSigpipe()
    #endif
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    return data.withUnsafeBytes { buffer -> Bool in
      guard let base = buffer.baseAddress else { return true }
      var offset = 0
      while offset < buffer.count {
        let written = PlatformC.write(descriptor, base + offset, buffer.count - offset)
        if written > 0 {
          offset += written
          continue
        }
        guard written < 0, errno == EAGAIN || errno == EINTR else { return true }
        let left = deadline - ContinuousClock.now
        guard left > .zero else { return false }
        let milliseconds = left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000
        var ready = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        _ = poll(&ready, 1, Int32(min(max(milliseconds, 1), 1000)))
      }
      return true
    }
  }
}
