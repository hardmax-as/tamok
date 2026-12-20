import Foundation

/// The first process in each terminal, for tools that report a pane's tty but not its pid (WezTerm's
/// `tty_name`, cmux's `tty`). The root is the process on that tty whose parent is not on it: the shell or
/// `login` the terminal started. The agent walk (`AgentProcessFinder`) starts there.
public enum TerminalRoots {
  /// `ttys012` for `/dev/ttys012` or `ttys012`; nil for anything else (untrusted input).
  public static func ttyName(_ raw: String?) -> String? {
    guard var name = raw?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
    if name.hasPrefix("/dev/") {
      name.removeFirst(5)
    }
    return name.wholeMatch(of: /tty[A-Za-z0-9]{1,16}/) != nil ? name : nil
  }

  /// Root pid per tty name. When several processes on a tty have a parent elsewhere, the lowest pid wins.
  public static func byTTY(_ processes: [TerminalProcess]) -> [String: Int32] {
    let ttyOf = Dictionary(processes.map { ($0.pid, $0.tty) }) { first, _ in first }
    var roots: [String: Int32] = [:]
    for process in processes {
      guard let tty = process.tty, ttyOf[process.ppid] ?? nil != tty else { continue }
      if let current = roots[tty], current < process.pid {
        continue
      }
      roots[tty] = process.pid
    }
    return roots
  }

  /// One `ps -axo pid=,ppid=,tty=,command=` snapshot.
  static func processes(runner: any CommandRunner) async -> [TerminalProcess] {
    await processesWithStatus(runner: runner).processes
  }

  static func processesWithStatus(runner: any CommandRunner) async -> (processes: [TerminalProcess], isComplete: Bool) {
    let request = CommandRequest("/bin/ps", ["-axo", "pid=,ppid=,tty=,command="], maxOutputBytes: 4 * 1024 * 1024)
    let result = try? await runner.run(request)
    let isComplete = result?.status == 0 && result?.truncated == false
    if !isComplete {
      DiscoveryCoverage.incomplete()
    }
    let output = result?.stdoutString ?? ""
    return (PlainTerminalParsers.processes(output), isComplete)
  }
}
