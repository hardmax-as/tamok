import Observation
import TamokProtocol

/// One session's latest CPU and memory (TAM-137). A view reads `usage` in a small label of its own, so a sample
/// redraws that label and nothing around it.
@Observable
public final class SessionResourceEntry {
  public internal(set) var usage: SessionResourceUsage?

  init() {}
}

/// The latest `sessionResources` sample from one host, as one observable entry per session id. Looking an entry up
/// never invalidates the caller; reading its `usage` does.
public final class SessionResourceBoard {
  /// Longer ids are dropped; the host's own ids are far shorter.
  static let maxIDBytes = 512
  /// Entries stay for the store's lifetime, so a view that holds one keeps seeing its updates.
  private var entries: [String: SessionResourceEntry] = [:]

  public init() {}

  /// The entry for `sessionId`, created empty on first use.
  public func entry(for sessionId: String) -> SessionResourceEntry {
    if let entry = entries[sessionId] {
      return entry
    }
    let entry = SessionResourceEntry()
    entries[sessionId] = entry
    return entry
  }

  /// Reverse lookup for the session ID owning `entry` (used by compact views that receive only `entry`).
  public func sessionId(for entry: SessionResourceEntry) -> String? {
    entries.first { $0.value === entry }?.key
  }

  /// Applies one sample. A session the sample leaves out loses its figures.
  func apply(_ sample: SessionResources) {
    var fresh: [String: SessionResourceUsage] = [:]
    for (id, usage) in sample.sessions.sorted(by: { $0.key < $1.key }).prefix(SessionResources.maxSessions)
      where id.utf8.count <= Self.maxIDBytes
    {
      fresh[id] = Self.sanitized(usage)
    }
    for (id, entry) in entries where fresh[id] == nil && entry.usage != nil {
      entry.usage = nil
    }
    for (id, usage) in fresh where entry(for: id).usage != usage {
      entry(for: id).usage = usage
    }
  }

  /// The connection ended; figures from it are no longer current.
  func clear() {
    for entry in entries.values where entry.usage != nil {
      entry.usage = nil
    }
  }

  /// Host data is untrusted: no negative counts, and no CPU figure that is not a finite, plausible percent.
  static func sanitized(_ usage: SessionResourceUsage) -> SessionResourceUsage {
    var copy = usage
    copy.cpuPercent = usage.cpuPercent.flatMap { $0.isFinite && $0 >= 0 ? min($0, 100_000) : nil }
    copy.processes = max(0, usage.processes)
    copy.unreadable = min(max(0, usage.unreadable), copy.processes)
    if let ports = usage.listeningPorts {
      let clean = ListeningPort.sanitizedList(ports)
      copy.listeningPorts = clean.isEmpty ? nil : clean
    }
    return copy
  }
}
