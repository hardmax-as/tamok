import Foundation
import Synchronization
@testable import TamokHost
import Testing

/// Kimi's data folder with one recorded session, and a process table the test controls.
final class KimiWorld: Sendable {
  static let session = "session_b363b7ba-1ebe-457b-aad6-8f19b5507002"
  static let other = "session_5b0e8f77-9c1d-4e0a-8b11-2f6d7c3a4e02"
  static let folder = "/work/shop"
  /// Above every real pid, so the host never inspects another process by accident.
  static let pid: Int32 = 2_000_000_001
  static let started = Date(timeIntervalSince1970: 1_797_874_636)

  let temp: TempDirectory
  private let starts = Mutex<[Int32: Date]>([pid: started, pid + 1: started, pid + 2: started])

  init() throws {
    temp = try TempDirectory()
    try addSession(Self.session)
  }

  deinit {
    temp.cleanup()
  }

  func enricher() -> KimiEnricher {
    KimiEnricher(
      store: { [path = temp.url.path] in KimiStore(path) },
      startedAt: { [self] pid in starts.withLock { $0[pid] } }
    )
  }

  static func folder(_ session: String, bucket: String = "wd_shop_0123456789ab") -> String {
    "sessions/\(bucket)/\(session)"
  }

  func addSession(_ session: String, bucket: String = "wd_shop_0123456789ab", title: String? = nil) throws {
    var state = try #require(JSONTest.object(Fixture.data("real/kimi/state.json")))
    state["id"] = session
    state["title"] = title ?? state["title"]
    let folder = Self.folder(session, bucket: bucket)
    _ = try temp.write(folder + "/state.json", JSONTest.data(state))
    _ = try temp.write(folder + "/agents/main/wire.jsonl", Fixture.data("real/kimi/wire.jsonl"))
  }

  func append(_ records: [[String: Any]], to session: String = KimiWorld.session) throws {
    let file = temp.url.appending(path: Self.folder(session) + "/agents/main/wire.jsonl")
    let lines = records.map(JSONTest.line).joined(separator: "\n") + "\n"
    try (Data(contentsOf: file) + Data(lines.utf8)).write(to: file)
  }

  /// A process opens a session, as Kimi records it. `opened` is the marker's time.
  @discardableResult
  func open(
    _ session: String = KimiWorld.session, pid: Int32 = KimiWorld.pid, bucket: String = "wd_shop_0123456789ab",
    opened: Date = KimiWorld.started, _ change: [String: Any] = [:]
  ) throws -> URL {
    var marker = try #require(JSONTest.object(Fixture.data("real/kimi/presence.json")))
    marker["pid"] = pid
    marker.merge(change) { _, new in new }
    let name = "\(pid)-2a1d8757-c917-4fd7-bbdc-cc40c55162d2.json"
    return try temp.write(
      Self.folder(session, bucket: bucket) + "/presence/" + name, JSONTest.data(marker), modified: opened
    )
  }

  func replaceProcess(_ pid: Int32 = KimiWorld.pid, started: Date?) {
    starts.withLock { $0[pid] = started }
  }

  static func process(_ pid: Int32 = KimiWorld.pid) -> KimiProcess {
    KimiProcess(pid: pid, cwd: folder)
  }
}
