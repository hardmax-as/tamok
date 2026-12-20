import Foundation
import Synchronization
import TamokProtocol

/// A source can return useful inbox rows even when part of its inventory was unreadable.
/// Track that loss on the individual asynchronous scan, never on a shared adapter instance.
final class DiscoveryCoverage: Sendable {
  @TaskLocal static var current: DiscoveryCoverage?
  struct Inventory: Sendable {
    var complete = true
    var scannedSystemProcesses = false
    var live: Set<ResumeConversation> = []
    var identified: Set<Int32> = []
    var unidentified: Set<Int32> = []
  }

  private let evidence = Mutex(Inventory())
  var inventory: Inventory {
    evidence.withLock { $0 }
  }

  /// The process census also sees agents whose multiplexer's socket has disappeared.
  /// Their native identity may come from another registered adapter in the same host.
  func observe(agent: StartAgent, pid: Int32, id: String?) {
    let conversation = ResumeConversation(agent: agent, id: id)
    evidence.withLock { scan in
      if let conversation {
        scan.live.insert(conversation)
        scan.identified.insert(pid)
      } else {
        scan.unidentified.insert(pid)
      }
    }
  }

  static func scannedSystemProcesses() {
    current?.evidence.withLock { $0.scannedSystemProcesses = true }
  }

  static func incomplete() {
    current?.evidence.withLock { $0.complete = false }
  }

  /// Preserve partial output for the inbox and record whether it can establish absence.
  static func inventory(_ result: CommandResult?) -> CommandResult? {
    guard let result, result.status == 0 else { incomplete(); return nil }
    if result.truncated {
      incomplete()
    }
    return result
  }

  static func parsed<T, U>(_ items: [T], using parse: (T) -> U?) -> [U] {
    let values = items.compactMap(parse)
    if values.count != items.count {
      incomplete()
    }
    return values
  }

  static func rows(_ object: [String: Any], key: String, limit: Int) -> ArraySlice<[String: Any]> {
    guard let values = object[key] as? [[String: Any]] else { incomplete(); return [] }
    return bounded(values, to: limit)
  }

  static func names(in directory: String) -> [String] {
    do {
      return try FileManager.default.contentsOfDirectory(atPath: directory)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      incomplete()
      return []
    }
  }

  static func bounded<C: Collection>(_ items: C, to limit: Int) -> C.SubSequence {
    if items.count > limit {
      incomplete()
    }
    return items.prefix(limit)
  }
}
