import Darwin
import Foundation

/// One fixture shell running in a terminal tab of the app under test.
struct FixtureShell: Hashable {
  let pid: Int32
  let started: UInt64
  let directory: URL

  private func file(_ suffix: String) -> URL {
    directory.appending(path: "\(pid).\(suffix)")
  }

  /// Writes one command line to the shell's FIFO. Never blocks if the shell has gone.
  func send(_ command: String) {
    let fd = open(file("ctl").path, O_WRONLY | O_NONBLOCK)
    guard fd >= 0 else { return }
    defer { close(fd) }
    let line = Array((command + "\n").utf8)
    _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  }

  func text(_ suffix: String) -> String? {
    try? String(contentsOf: file(suffix), encoding: .utf8)
  }

  func remove(_ suffix: String) {
    try? FileManager.default.removeItem(at: file(suffix))
  }

  var probe: UInt64? {
    text("probe").flatMap { UInt64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  /// The key log as (byte, read, echo written) after a `dump` command.
  func keys() async -> [KeyRecord] {
    remove("keys")
    send("dump")
    let log = await BenchClock.poll(timeout: 5, interval: 20) { text("keys") }
    return (log ?? "").split(separator: "\n").compactMap { line in
      let fields = line.split(separator: ",").compactMap { UInt64($0) }
      return fields.count == 3 ? KeyRecord(byte: UInt8(fields[0]), read: fields[1], written: fields[2]) : nil
    }
  }

  func flood() -> FloodResult? {
    text("flood").flatMap { try? JSONDecoder().decode(FloodResult.self, from: Data($0.utf8)) }
  }
}

struct KeyRecord {
  let byte: UInt8
  let read: UInt64
  let written: UInt64
}

struct FloodResult: Codable {
  let lines: Int
  let elapsedNS: UInt64
  let rate: Int

  enum CodingKeys: String, CodingKey {
    case lines, rate
    case elapsedNS = "elapsed_ns"
  }
}

/// Shells register themselves by writing `<pid>.json` into the run's shells directory.
struct ShellRegistry {
  let directory: URL

  func current() -> [FixtureShell] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.filter { $0.hasSuffix(".json") }.compactMap { name in
      guard let data = FileManager.default.contents(atPath: directory.appending(path: name).path),
            let entry = try? JSONDecoder().decode(Registration.self, from: data), Processes.alive(entry.pid)
      else { return nil }
      return FixtureShell(pid: entry.pid, started: entry.startedNS, directory: directory)
    }.sorted { $0.started < $1.started }
  }

  func waitForNew(besides known: Set<FixtureShell>, timeout: Double) async -> FixtureShell? {
    await BenchClock.poll(timeout: timeout, interval: 5) {
      current().first { !known.contains($0) }
    }
  }

  func reset() {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    for name in names {
      try? FileManager.default.removeItem(at: directory.appending(path: name))
    }
  }
}

private struct Registration: Decodable {
  let pid: Int32
  let startedNS: UInt64

  enum CodingKeys: String, CodingKey {
    case pid
    case startedNS = "started_ns"
  }
}
