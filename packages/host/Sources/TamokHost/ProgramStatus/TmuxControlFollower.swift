import Foundation
import Synchronization

/// One tmux session on one server, followed by one control-mode client.
public struct TmuxFollowTarget: Hashable, Sendable {
  public var socket: String
  public var session: String

  public init(socket: String, session: String) {
    self.socket = socket
    self.session = session
  }
}

/// OSC 7501 program status per terminal pane, for a source to rank above its state files and screens.
public protocol ProgramStatusFeed: Sendable {
  /// Follows exactly these sessions: starts what is missing (or exited), stops the rest.
  func follow(_ targets: [TmuxFollowTarget]) async
  func summary(socket: String, pane: String) async -> ProgramStatusSummary?
}

/// A running control client. `terminate()` ends it; it is never written to.
public protocol ControlClientHandle: Sendable {
  func terminate()
}

/// Starts a long-running read-only client process. A protocol so tests never start tmux.
public protocol ControlClientLauncher: Sendable {
  func launch(
    executable: String,
    arguments: [String],
    onOutput: @escaping @Sendable (Data) -> Void,
    onExit: @escaping @Sendable () -> Void
  ) throws -> any ControlClientHandle
}

/// Follows tmux sessions with `tmux -S <socket> -C attach-session -t =<session> -f ignore-size`, because tmux
/// keeps OSC 7501 out of `capture-pane` but passes a pane's raw output to control clients (TAM-37).
///
/// What the user may notice, and why it is safe (docs/CLAUDE.md, "watch freely"; docs/STACK.md):
/// - The client counts as attached (`tmux ls` shows it), but `ignore-size` keeps it out of window sizing, so
///   it never resizes a pane.
/// - It never sends a command: its stdin stays open and empty. (tmux 3.8 ends a `read-only` control client at
///   once, so the flag cannot be used; not writing is the guarantee.)
/// - It ends when the session ends, when `stop()` runs, or when the host exits (stdin closes).
public actor TmuxControlFollower: ProgramStatusFeed {
  private struct Client {
    var handle: any ControlClientHandle
    var running: Bool
  }

  private let tmuxPath: String
  private let launcher: any ControlClientLauncher
  private let restartDelay: Duration
  private let now: @Sendable () -> Date
  private var clients: [TmuxFollowTarget: Client] = [:]
  private var exitedAt: [TmuxFollowTarget: ContinuousClock.Instant] = [:]
  private var streams: [String: TmuxControlStream] = [:]

  public init(
    tmuxPath: String,
    launcher: any ControlClientLauncher = ProcessControlLauncher(),
    restartDelay: Duration = .seconds(10),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.tmuxPath = tmuxPath
    self.launcher = launcher
    self.restartDelay = restartDelay
    self.now = now
  }

  public var runningCount: Int {
    clients.values.filter(\.running).count
  }

  public func follow(_ targets: [TmuxFollowTarget]) {
    let wanted = Set(targets)
    for (target, client) in clients where !wanted.contains(target) {
      client.handle.terminate()
      clients[target] = nil
    }
    for target in targets where clients[target]?.running != true {
      if let exited = exitedAt[target], ContinuousClock.now - exited < restartDelay {
        continue
      }
      start(target)
    }
  }

  public func summary(socket: String, pane: String) -> ProgramStatusSummary? {
    streams[socket]?.summary(pane: pane)
  }

  public func stop() {
    for client in clients.values {
      client.handle.terminate()
    }
    clients.removeAll()
  }

  private func start(_ target: TmuxFollowTarget) {
    let arguments = ["-S", target.socket, "-C", "attach-session", "-t", "=" + target.session, "-f", "ignore-size"]
    do {
      let handle = try launcher.launch(
        executable: tmuxPath,
        arguments: arguments,
        onOutput: { [weak self] data in
          guard let self else { return }
          Task { await self.receive(data, socket: target.socket) }
        },
        onExit: { [weak self] in
          guard let self else { return }
          Task { await self.exited(target) }
        }
      )
      clients[target] = Client(handle: handle, running: true)
      exitedAt[target] = nil
    } catch {
      exitedAt[target] = ContinuousClock.now
    }
  }

  private func receive(_ data: Data, socket: String) {
    var stream = streams[socket] ?? TmuxControlStream()
    stream.feed(data, at: now())
    streams[socket] = stream
  }

  private func exited(_ target: TmuxFollowTarget) {
    clients[target]?.running = false
    exitedAt[target] = ContinuousClock.now
  }
}

/// `ControlClientLauncher` on Foundation `Process`: argv only (no shell), stdin an open pipe that is never
/// written, stdout read as it arrives, stderr discarded.
public struct ProcessControlLauncher: ControlClientLauncher {
  public init() {}

  public func launch(
    executable: String,
    arguments: [String],
    onOutput: @escaping @Sendable (Data) -> Void,
    onExit: @escaping @Sendable () -> Void
  ) throws -> any ControlClientHandle {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    output.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
      } else {
        onOutput(data)
      }
    }
    let reader = output.fileHandleForReading
    process.terminationHandler = { _ in
      reader.readabilityHandler = nil
      onExit()
    }
    try process.run()
    return ProcessHandle(process: process, input: input)
  }

  final class ProcessHandle: ControlClientHandle {
    /// The pipe keeps the client's stdin open (and empty) until the handle terminates it.
    private let state: Mutex<(process: Process, input: Pipe)?>

    init(process: Process, input: Pipe) {
      state = Mutex((process, input))
    }

    func terminate() {
      state.withLock { state in
        guard let (process, input) = state else { return }
        if process.isRunning {
          process.terminate()
        }
        try? input.fileHandleForWriting.close()
        state = nil
      }
    }
  }
}
