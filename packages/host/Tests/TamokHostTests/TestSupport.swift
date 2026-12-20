import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol

/// A fresh temporary data directory per test (never the real ~/Library/Application Support/Tamok).
func makeTempDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("tamok-host-tests-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

/// A clock tests can move.
final class TestClock: Sendable {
  private let value: Mutex<Date>

  init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
    value = Mutex(start)
  }

  var now: Date {
    value.withLock { $0 }
  }

  func advance(_ seconds: TimeInterval) {
    value.withLock { $0 = $0.addingTimeInterval(seconds) }
  }
}

/// Reads a hook body from packages/host/Tests/Fixtures/claude-hooks (documented shapes, invented values).
func hookFixture(_ name: String) throws -> Data {
  let url = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures/claude-hooks/\(name).json")
  return try Data(contentsOf: url)
}

struct TimeoutError: Error {}

/// Polls `condition` until it holds or `timeout` passes.
func eventually(
  timeout: Duration = .seconds(3),
  _ condition: @Sendable () async throws -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if try await condition() {
      return
    }
    try await Task.sleep(for: .milliseconds(20))
  }
  throw TimeoutError()
}

extension Outbox {
  /// The next queued frame, decoded again, or nil once the outbox has ended.
  func nextFrame() async -> ServerFrame? {
    guard let text = await next() else { return nil }
    return try? WireCoding.decoder().decode(ServerFrame.self, from: Data(text.utf8))
  }
}
