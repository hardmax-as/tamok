import Foundation

/// One snapshot of the process tree, parsed from `ps -axo pid=,ppid=,command=`.
/// A single snapshot is used because `pgrep -P` does not see root-owned `login` processes
/// that SupaCode/zmx put between the session and the shell.
public struct ProcessTable: Sendable {
  public struct Entry: Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    public let command: String
  }

  /// Whether the command succeeded and its output fit within the capture limit.
  let isComplete: Bool
  public let entries: [Int32: Entry]

  /// Parses `ps` output. Lines that do not start with two integers are skipped.
  /// Commands are capped at `maxCommandLength` characters (session data is untrusted input).
  public init(psOutput: String, maxCommandLength: Int = 4096, isComplete: Bool = true) {
    self.isComplete = isComplete
    var entries: [Int32: Entry] = [:]
    for line in psOutput.split(separator: "\n", omittingEmptySubsequences: true) {
      let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
      guard parts.count >= 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
      let command = parts.count > 2 ? String(parts[2].prefix(maxCommandLength)) : ""
      entries[pid] = Entry(pid: pid, ppid: ppid, command: command)
    }
    self.entries = entries
  }

  public func children(of pid: Int32) -> [Entry] {
    entries.values.filter { $0.ppid == pid }.sorted { $0.pid < $1.pid }
  }

  /// All descendants, breadth first.
  public func descendants(of pid: Int32) -> [Entry] {
    var result: [Entry] = []
    var queue = children(of: pid)
    while !queue.isEmpty {
      let next = queue.removeFirst()
      result.append(next)
      queue.append(contentsOf: children(of: next.pid))
    }
    return result
  }
}
