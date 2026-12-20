import Foundation
import Synchronization
@testable import TamokHost

/// A scripted njunis daemon: answers from the synthetic fixtures (invented numbers, real shape) and
/// records every request. Never opens a socket.
final class FakeNjunis: NjunisTransport {
  struct Request: Equatable {
    var path: String
    var from: Int64?
    var to: Int64?
    var bearer: String?
    var window: NjunisReadWindow
  }

  enum Mode {
    case fixtures
    case historyTimeout
    case statusDown
    case slowMonth
    case down
    case status(Int)
    case body(Data)
  }

  private struct State {
    var mode = Mode.fixtures
    var requests: [Request] = []
  }

  private let state = Mutex(State())
  let windows: EarningsWindows

  init(windows: EarningsWindows) {
    self.windows = windows
  }

  var mode: Mode {
    get { state.withLock { $0.mode } }
    set { state.withLock { $0.mode = newValue } }
  }

  var requests: [Request] {
    state.withLock { $0.requests }
  }

  func get(
    _ url: URL,
    bearer: String?,
    maxBytes _: Int,
    window: NjunisReadWindow
  ) async throws(NjunisError) -> (status: Int, body: Data) {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let from = items.first { $0.name == "from" }?.value.flatMap { Int64($0) }
    let to = items.first { $0.name == "to" }?.value.flatMap { Int64($0) }
    let mode = state.withLock { state in
      state.requests.append(Request(path: url.path, from: from, to: to, bearer: bearer, window: window))
      return state.mode
    }
    switch mode {
    case .down:
      throw .unreachable
    case let .status(code):
      return (code, Data())
    case let .body(data):
      return (200, data)
    case .fixtures, .slowMonth, .historyTimeout, .statusDown:
      if case .historyTimeout = mode, window == .history {
        throw .unreachable
      }
      if case .statusDown = mode, url.path == "/status" {
        throw .unreachable
      }
      if case .slowMonth = mode, url.path == "/roi", from == NjunisClient.milliseconds(windows.month) {
        try? await Task.sleep(for: .seconds(7))
      }
      return try fixture(path: url.path, from: from)
    }
  }

  private func fixture(path: String, from: Int64?) throws(NjunisError) -> (Int, Data) {
    if path == "/plan-usage" {
      guard let body = try? Fixture.data("real/njunis/plan-usage-billing.json") else { throw .unexpectedShape }
      return (200, body)
    }
    if path == "/healthz" || path == "/report/summary" {
      let file = path == "/healthz" ? "healthz"
        : from == NjunisClient.milliseconds(windows.today) ? "summary-today" : "summary-week"
      guard let data = try? Fixture.data("real/njunis/\(file).json") else { throw .unexpectedShape }
      return (200, data)
    }
    let file = if path == "/status" {
      "status"
    } else if from == NjunisClient.milliseconds(windows.today) {
      "roi-today"
    } else if from == NjunisClient.milliseconds(windows.week) {
      "roi-week"
    } else {
      "roi-month"
    }
    guard let data = try? Fixture.data("synthetic/njunis/\(file).json") else { throw .unexpectedShape }
    return (200, data)
  }
}

/// Shared fixture values for the njunis tests.
enum NjunisFixture {
  /// 2026-11-27T16:00:00Z, a Friday; the fixtures' `generatedAt`.
  static let now = Date(timeIntervalSince1970: 1_795_795_200)
  static let utc = EarningsWindows.calendar(timeZone: TimeZone(identifier: "UTC") ?? .gmt)

  static func roi(_ name: String) throws -> NjunisRoi {
    try JSONDecoder().decode(NjunisRoi.self, from: Fixture.data("synthetic/njunis/\(name).json"))
  }

  static func status() throws -> NjunisStatus {
    try JSONDecoder().decode(NjunisStatus.self, from: Fixture.data("synthetic/njunis/status.json"))
  }
}

/// A value shared between a test and the closures it hands to the code under test.
final class LockedValue<Value: Sendable>: Sendable {
  private let storage: Mutex<Value>

  init(_ value: Value) {
    storage = Mutex(value)
  }

  var value: Value {
    get { storage.withLock { $0 } }
    set { storage.withLock { $0 = newValue } }
  }
}
