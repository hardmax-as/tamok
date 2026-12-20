import Darwin
import Foundation
import Synchronization

/// Commands and terminals share this process's descriptor table. SwiftTerm forks a terminal and execs its program
/// without closing inherited descriptors, and `Pipe()` makes descriptors that survive exec. A terminal forked while
/// a command's pipe is open therefore keeps the pipe's write end for as long as the terminal runs, and the command's
/// reader never sees end of file. The terminal's program also inherits the pipe.
///
/// Pipes are made close-on-exec while `lock` is held, and terminals are forked only while holding it, so no
/// terminal is forked between a pipe's creation and its close-on-exec flag.
nonisolated enum ProcessLaunch {
  private static let lock = Mutex(())

  /// A pipe that a forked terminal's program cannot inherit. `Process` still connects it to its child: `dup2`
  /// clears close-on-exec on the child's copy.
  static func pipe() -> Pipe {
    lock.withLock { _ in
      let pipe = Pipe()
      for descriptor in [pipe.fileHandleForReading.fileDescriptor, pipe.fileHandleForWriting.fileDescriptor] {
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
      }
      return pipe
    }
  }

  /// Runs `fork`, which forks a terminal, while no pipe is being made.
  static func forking(_ fork: () -> Void) {
    lock.withLock { _ in fork() }
  }
}
