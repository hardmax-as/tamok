import Foundation
import XCTest

/// The fixture host's test controls (`FixtureControl` in TamokHost), over loopback: the Simulator shares
/// the Mac's network stack.
struct FixtureHost {
  static let unset = FixtureHost(baseURL: URL(fileURLWithPath: "/"), code: "")

  let baseURL: URL
  let code: String

  struct Write: Decodable {
    var sessionId: String
    var kind: String
    var text: String?
    var key: String?
    var decision: String?
    var ptyInput: [String]?
    /// Live typing (TAM-133): backspaces before `text`; `key` is "enter" only for Send.
    var deleteCount: Int?
  }

  struct AuditEntry: Decodable {
    var sessionId: String
    var kind: String
    var byteCount: Int
    var result: String
    /// What a settings write changed (TAM-50).
    var detail: String?
  }

  /// A file in the host's attachment store (TAM-25).
  struct Attachment: Decodable {
    var path: String
    var byteCount: Int
  }

  struct State: Decodable {
    var instance: String
    var writes: [Write]
    var audit: [AuditEntry]
    var attachments: [Attachment]?
  }

  static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> FixtureHost? {
    guard let host = environment["TAMOK_E2E_HOST"], let url = URL(string: host),
          let code = environment["TAMOK_E2E_CODE"], !code.isEmpty else { return nil }
    return FixtureHost(baseURL: url, code: code)
  }

  func state() async throws -> State {
    let (data, _) = try await send(request("/fixtures/state", method: "GET"))
    return try JSONDecoder().decode(State.self, from: data)
  }

  func post(_ path: String, json: [String: String]? = nil) async throws {
    var request = request(path, method: "POST")
    if let json {
      request.httpBody = try JSONSerialization.data(withJSONObject: json)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    _ = try await send(request)
  }

  func isUp() async -> Bool {
    var request = URLRequest(url: baseURL.appending(path: "v1/health"), timeoutInterval: 1)
    request.cachePolicy = .reloadIgnoringLocalCacheData
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode == 200
  }

  func waitUntilUp(timeout: TimeInterval = 30) async throws {
    try await wait(timeout: timeout, "the fixture host did not come up") { await isUp() }
  }

  /// Until a host process other than `instance` answers.
  func waitForRestart(from instance: String, timeout: TimeInterval = 30) async throws {
    try await wait(timeout: timeout, "the fixture host did not restart") {
      guard await isUp(), let state = try? await state() else { return false }
      return state.instance != instance
    }
  }

  private func wait(timeout: TimeInterval, _ message: String, _ condition: () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await condition() {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTFail(message)
    throw XCTSkip(message)
  }

  private func request(_ path: String, method: String) -> URLRequest {
    // Reset also recreates the Git fixture. Give that disk work time on a busy build machine.
    let timeout: TimeInterval = path == "/fixtures/reset" ? 90 : 10
    var request = URLRequest(url: baseURL.appending(path: String(path.dropFirst())), timeoutInterval: timeout)
    request.httpMethod = method
    request.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
    return request
  }

  private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      let status = (response as? HTTPURLResponse)?.statusCode ?? -1
      XCTFail("\(request.httpMethod ?? "") \(request.url?.path() ?? "") answered \(status)")
      throw URLError(.badServerResponse)
    }
    return (data, http)
  }
}
