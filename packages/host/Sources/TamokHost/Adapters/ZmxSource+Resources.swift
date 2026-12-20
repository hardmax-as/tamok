import Foundation

public extension ZmxSource {
  /// Each session's daemon, so its own process counts with the shell, agent, and dev servers under it (TAM-137,
  /// TAM-245). Without a verified daemon, falls back to the process zmx started.
  func processRoots() async -> [String: [Int32]] {
    records.values.reduce(into: [:]) { roots, record in
      if let daemon = record.daemon {
        roots[record.sessionID] = [daemon]
      } else {
        roots[record.sessionID] = [record.entry.pid]
      }
    }
  }
}

extension ZmxSource {
  /// A zmx daemon keeps the command line of the `zmx attach` or `zmx run` that forked it.
  static func isDaemon(_ command: String) -> Bool {
    guard let executable = command.split(separator: " ", maxSplits: 1).first else { return false }
    return executable == "zmx" || executable.hasSuffix("/zmx")
  }
}
