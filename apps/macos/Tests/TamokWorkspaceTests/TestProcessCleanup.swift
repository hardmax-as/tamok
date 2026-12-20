import Darwin
import Foundation
import TamokProtocol
@testable import TamokWorkspace

/// Tears down disposable zmx daemons and their child process groups before test directories are deleted.
nonisolated enum ZmxTestCleanup {
  private struct ProcessEntry {
    let pid: pid_t
    let ppid: pid_t
    let pgid: pid_t
    let commandName: String
    let args: String
  }

  static func terminateAll(
    sockets: URL,
    environment: [String: String],
    root: URL,
    zmxExecutable: String? = nil
  ) {
    let zmx = zmxExecutable ?? resolveZmx(home: root)
    var seedChildren: [pid_t] = []
    if let zmx, FileManager.default.isExecutableFile(atPath: zmx),
       FileManager.default.fileExists(atPath: sockets.path)
    {
      let list = LocalCommand.read(zmx, ["ls"], environment: environment)
        .flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
      for line in list.split(separator: "\n") {
        let fields = line.trimmingCharacters(in: .whitespaces).split(separator: "\t")
        if let pid = fields.first(where: { $0.hasPrefix("pid=") }).flatMap({ pid_t($0.dropFirst(4)) }) {
          seedChildren.append(pid)
        }
        if let name = fields.first(where: { $0.hasPrefix("name=") })?.dropFirst(5), !name.isEmpty {
          _ = LocalCommand.read(zmx, ["kill", "--force", String(name)], environment: environment)
        }
      }
    }
    killMatchingProcesses(seedChildren: seedChildren, rootPath: root.path)
  }

  static func stopProcessTree(children: [pid_t]) {
    killMatchingProcesses(seedChildren: children, rootPath: nil)
  }

  private static func resolveZmx(home: URL) -> String? {
    let candidates = ZmxInstallation.candidates(home: home) + ZmxInstallation.candidates()
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  private static func killMatchingProcesses(seedChildren: [pid_t], rootPath: String?) {
    let entries = snapshotProcesses()
    guard !entries.isEmpty else { return }
    let selfPID = getpid()
    let selfPGID = getpgrp()
    let byPID = Dictionary(uniqueKeysWithValues: entries.map { ($0.pid, $0) })
    let targets = collectTargets(
      entries: entries,
      byPID: byPID,
      seedChildren: seedChildren,
      rootPath: rootPath,
      selfPID: selfPID
    )
    guard !targets.isEmpty else { return }

    let groups = Set(targets.compactMap { pid -> pid_t? in
      guard let pgid = byPID[pid]?.pgid, pgid > 1, pgid != selfPGID else { return nil }
      return pgid
    })
    for pgid in groups {
      kill(-pgid, SIGKILL)
    }
    for pid in targets {
      kill(pid, SIGKILL)
    }
  }

  private static func collectTargets(
    entries: [ProcessEntry],
    byPID: [pid_t: ProcessEntry],
    seedChildren: [pid_t],
    rootPath: String?,
    selfPID: pid_t
  ) -> Set<pid_t> {
    var targets = Set(seedChildren.filter { $0 > 1 && $0 != selfPID })
    if let rootPath, !rootPath.isEmpty {
      for entry in entries where entry.pid > 1 && entry.pid != selfPID && entry.args.contains(rootPath) {
        targets.insert(entry.pid)
      }
    }
    for pid in Array(targets) {
      if let parentPID = byPID[pid]?.ppid,
         let parent = byPID[parentPID],
         parent.pid > 1, parent.pid != selfPID, parent.commandName == "zmx"
      {
        targets.insert(parent.pid)
      }
    }
    var expanded = true
    while expanded {
      expanded = false
      for entry in entries where entry.pid > 1 && entry.pid != selfPID && targets.contains(entry.ppid) {
        if targets.insert(entry.pid).inserted {
          expanded = true
        }
      }
    }
    return targets
  }

  private static func snapshotProcesses() -> [ProcessEntry] {
    guard let data = LocalCommand.read("/bin/ps", ["-axo", "pid=,ppid=,pgid=,args="]),
          let text = String(bytes: data, encoding: .utf8)
    else {
      return []
    }
    var entries: [ProcessEntry] = []
    for line in text.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
      guard parts.count == 4,
            let pid = pid_t(parts[0]),
            let ppid = pid_t(parts[1]),
            let pgid = pid_t(parts[2])
      else { continue }
      let args = String(parts[3])
      let firstToken = args.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
      let commandName = URL(filePath: firstToken).lastPathComponent
      entries.append(ProcessEntry(pid: pid, ppid: ppid, pgid: pgid, commandName: commandName, args: args))
    }
    return entries
  }
}
