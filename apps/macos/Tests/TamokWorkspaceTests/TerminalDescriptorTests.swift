import Foundation
import Synchronization
@testable import TamokWorkspace
import Testing

/// Terminals and commands share the app's descriptor table. A terminal opened while a command starts must not keep
/// the command's pipe: the command's reader, such as the sidebar's `git worktree list`, would then wait for the
/// terminal to exit instead of the command, and give up at its deadline.
@Suite(.timeLimit(.minutes(5)))
struct TerminalDescriptorTests {
  /// Set once every terminal is open, which ends the reads.
  private final nonisolated class Done: Sendable {
    private let value = Mutex(false)

    var isSet: Bool {
      value.withLock { $0 }
    }

    func set() {
      value.withLock { $0 = true }
    }
  }

  /// Reads `echo` until `done`, and returns how many reads ran and how many waited out their whole deadline. Only
  /// a terminal holding the pipe open makes `echo` take that long. A 256 KiB environment makes each launch slow
  /// enough that terminals open while pipes are being handed to children.
  @concurrent private static func reads(until done: Done, deadline: Duration) async -> (count: Int, lost: Int) {
    let environment = ["PATH": "/usr/bin:/bin", "TAMOK_PADDING": String(repeating: "x", count: 256 * 1024)]
    var count = 0
    while !done.isSet || count < 50 {
      let start = ContinuousClock.now
      let output = LocalCommand.read("/bin/echo", ["ok"], environment: environment, timeout: deadline)
      count += 1
      if output == nil, ContinuousClock.now - start >= deadline {
        return (count, 1)
      }
    }
    return (count, 0)
  }

  @Test func terminalsOpenedWhileCommandsStartLeaveTheirPipesAlone() async {
    let done = Done()
    async let result = Self.reads(until: done, deadline: Readiness.deadline)
    var terminals: [LocalTerminal] = []
    for _ in 0 ..< 30 {
      let terminal = LocalTerminal()
      terminal.startProcess(executable: "/bin/sleep", args: ["60"], environment: [], currentDirectory: "/")
      terminals.append(terminal)
      try? await Task.sleep(for: .milliseconds(15))
    }
    done.set()
    let (count, lost) = await result
    terminals.forEach { $0.terminate() }
    #expect(lost == 0, "a terminal kept a command's pipe, so its read waited for the terminal (\(count) reads)")
  }
}
