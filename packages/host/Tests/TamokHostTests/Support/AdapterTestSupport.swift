import Foundation
import Synchronization
@testable import TamokHost

/// Fixtures live next to the tests: `real/` holds scrubbed copies of real files (scripts/scrub-fixture),
/// `synthetic/` small hand-written ones for logic tests.
enum Fixture {
  static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Fixtures")

  static func url(_ path: String) -> URL {
    root.appending(path: path)
  }

  static func data(_ path: String) throws -> Data {
    try Data(contentsOf: url(path))
  }

  static func text(_ path: String) throws -> String {
    try String(contentsOf: url(path), encoding: .utf8)
  }

  /// JSON Lines objects of a fixture file.
  static func lines(_ path: String) throws -> [[String: Any]] {
    try JSONLines.objects(data(path))
  }
}

/// A scratch directory under the system temp dir, removed by `cleanup()`.
struct TempDirectory {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory.appending(path: "tamok-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func write(_ relative: String, _ data: Data, modified: Date? = nil) throws -> URL {
    let file = url.appending(path: relative)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file)
    if let modified {
      try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }
    return file
  }

  func write(_ relative: String, _ text: String, modified: Date? = nil) throws -> URL {
    try write(relative, Data(text.utf8), modified: modified)
  }

  func cleanup() {
    try? FileManager.default.removeItem(at: url)
  }
}

/// Records every request and answers from a handler. Never runs a real process.
final class FakeCommandRunner: CommandRunner {
  typealias Handler = @Sendable (CommandRequest) -> CommandResult?
  private let handler: Handler
  private let log = Mutex<[CommandRequest]>([])

  init(_ handler: @escaping Handler) {
    self.handler = handler
  }

  func run(_ request: CommandRequest) async throws -> CommandResult {
    log.withLock { $0.append(request) }
    guard var result = handler(request) else {
      throw CommandRunnerError.launchFailed((request.executable as NSString).lastPathComponent)
    }
    // Like ProcessCommandRunner: stdout is capped at the request's limit.
    if result.stdout.count > request.maxOutputBytes {
      result.stdout = result.stdout.prefix(request.maxOutputBytes)
      result.truncated = true
    }
    return result
  }

  var requests: [CommandRequest] {
    log.withLock { $0 }
  }

  /// Requests whose argv starts with `prefix`.
  func requests(_ executableSuffix: String, _ prefix: [String]) -> [CommandRequest] {
    requests.filter { $0.executable.hasSuffix(executableSuffix) && Array($0.arguments.prefix(prefix.count)) == prefix }
  }
}

enum JSONTest {
  static func object(_ data: Data) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  static func array(_ data: Data) -> [[String: Any]]? {
    try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
  }

  static func data(_ value: Any) -> Data {
    (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
  }

  /// One JSON Lines line (no newline).
  static func line(_ value: Any) -> String {
    String(bytes: data(value), encoding: .utf8) ?? ""
  }

  /// A Claude transcript message line.
  static func claudeLine(_ type: String, _ uuid: String, content: Any, extra: [String: Any] = [:]) -> String {
    var object: [String: Any] = ["type": type, "uuid": uuid, "message": ["role": type, "content": content]]
    object.merge(extra) { _, new in new }
    return line(object)
  }
}
