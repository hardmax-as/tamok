import Foundation
import Synchronization

/// One transcript read with a wider tail than the subscription's, for "Load earlier" (TAM-179). The Claude and
/// Codex readers use `tailBytes` instead of their configured budget when it is set, and note in `report` whether
/// that tail covered the whole file. Every source that reads through them pages without changes of its own.
enum TranscriptReading {
  final class Report: Sendable {
    private let covered = Mutex<Bool?>(nil)

    /// Whether the last read covered the whole file; nil when no reader said (sources with their own storage).
    var wholeFile: Bool? {
      covered.withLock { $0 }
    }

    func read(fileSize: UInt64, budget: Int) {
      covered.withLock { $0 = fileSize <= UInt64(max(budget, 0)) }
    }
  }

  @TaskLocal static var tailBytes: Int?
  @TaskLocal static var report: Report?
}
