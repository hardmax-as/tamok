import Foundation
import Synchronization
@testable import TamokHost
import Testing

/// Kimi's data folder with one fixture session, and a clock and process table the test controls.
final class KimiWorld: Sendable {
  static let session = "session_0f6d2c1e-3a41-4c55-9f10-7a2b6c8d9e01"
  static let other = "session_5b0e8f77-9c1d-4e0a-8b11-2f6d7c3a4e02"
  static let started = Date(timeIntervalSince1970: 1_797_839_000)
  static let folder = "/work/shop"
  /// Above every real pid, so the host never inspects another process by accident.
  static let pid: Int32 = 2_000_000_001

  let temp: TempDirectory
  private let clock = Mutex(ContinuousClock.now)
  private let date = Mutex(Date(timeIntervalSince1970: 1_797_841_000))
  private let input = Mutex<[Int32: Date]>([:])
  private let starts = Mutex<[Int32: Date]>([pid: started, pid + 1: started, pid + 2: started])

  init() throws {
    temp = try TempDirectory()
    try addSession(Self.session)
    try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
  }

  deinit {
    temp.cleanup()
  }

  var locks: URL {
    temp.url.appending(path: "locks/sessions")
  }

  func enricher() -> KimiEnricher {
    KimiEnricher(system: .init(
      store: { [path = temp.url.path] in KimiStore(path) },
      startedAt: { [self] pid in starts.withLock { $0[pid] } },
      lastInput: { [self] pid in input.withLock { $0[pid] } },
      clock: { [self] in clock.withLock { $0 } },
      date: { [self] in date.withLock { $0 } },
      sampleInterval: nil
    ))
  }

  /// Someone types in the process's terminal.
  func type(in pid: Int32 = KimiWorld.pid) {
    let now = date.withLock { $0 }
    input.withLock { $0[pid] = now }
  }

  static func wire(_ session: String, bucket: String = "wd_shop_0123456789ab") -> String {
    "sessions/\(bucket)/\(session)/agents/main/wire.jsonl"
  }

  func addSession(_ session: String, bucket: String = "wd_shop_0123456789ab", title: String? = nil) throws {
    var state = try #require(JSONTest.object(Fixture.data("synthetic/kimi/state.json")))
    state["id"] = session
    state["title"] = title ?? state["title"]
    _ = try temp.write("sessions/\(bucket)/\(session)/state.json", JSONTest.data(state))
    _ = try temp.write(Self.wire(session, bucket: bucket), Fixture.data("synthetic/kimi/wire.jsonl"))
  }

  func append(_ records: [[String: Any]], to session: String = KimiWorld.session) throws {
    let file = temp.url.appending(path: Self.wire(session))
    let lines = records.map(JSONTest.line).joined(separator: "\n") + "\n"
    try (Data(contentsOf: file) + Data(lines.utf8)).write(to: file)
  }

  func lock(
    _ session: String = KimiWorld.session, pid: Int32 = KimiWorld.pid, _ change: [String: Any] = [:]
  ) throws {
    var lock = try #require(JSONTest.object(Fixture.data("synthetic/kimi/session.lock")))
    lock["pid"] = pid
    lock["token"] = "\(pid):fixture"
    lock["hostname"] = KimiStore.hostname
    lock.merge(change) { _, new in new }
    // Kimi never writes into an existing lock: it removes the old one and links a new one.
    try? unlock(session)
    _ = try temp.write("locks/sessions/\(session).lock", JSONTest.data(lock))
  }

  func unlock(_ session: String = KimiWorld.session) throws {
    try FileManager.default.removeItem(at: locks.appending(path: session + ".lock"))
  }

  func pass(_ duration: Duration) {
    clock.withLock { $0 += duration }
    date.withLock { $0 += Double(duration.components.seconds) }
  }

  func replaceProcess(_ pid: Int32 = KimiWorld.pid, started: Date?) {
    starts.withLock { $0[pid] = started }
  }

  static func process(_ pid: Int32 = KimiWorld.pid, reported: String? = nil) -> KimiProcess {
    KimiProcess(pid: pid, cwd: folder, reportedSession: reported)
  }
}
