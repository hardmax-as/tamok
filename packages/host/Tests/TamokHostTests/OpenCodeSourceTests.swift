#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OpenCodeSourceTests {
  private static let empty = Data(#"{"data":[]}"#.utf8)
  private static let noPending = Data(#"{"location":{"directory":"/example/project"},"data":[]}"#.utf8)
  private static let session = "ses_example"

  private func source(permission: Data = Self.noPending, form: Data = Self.noPending) -> OpenCodeSource {
    OpenCodeSource { path in
      switch path {
      case "/api/session?limit=50&order=desc&archived=false": try Fixture.data("real/opencode/session.json")
      case "/api/permission/request?location%5Bdirectory%5D=%2Fexample%2Fproject": permission
      case "/api/form?location%5Bdirectory%5D=%2Fexample%2Fproject": form
      case "/api/session/ses_example/message?limit=20&order=desc": try Fixture.data("real/opencode/messages.json")
      case "/api/session/ses_example/message?limit=20&cursor=fixture%2Dcursor": Self.empty
      default: throw URLError(.badURL)
      }
    }
  }

  @Test func serviceFixtureMapsModelStatusMessagesAndPermissions() async throws {
    let api = try source(permission: Fixture.data("real/opencode/permission.json"))
    let rows = try await api.discover()
    let row = try #require(rows.first)
    #expect(row.agentSessionID == Self.session && row.model?.name == "local/fixture")
    #expect(row.state == .needsYou(reason: .permission) && row.capabilities == [.readTranscript])
    #expect(row.pendingPermission == nil)
    let entries = try await api.transcript(sessionID: Self.session, limit: 20)
    #expect(entries.map(\.text) == ["Sample user message"] && entries.first?.role == .user)
    await #expect(throws: SourceError.notSupported) {
      try await api.answer(permissionID: "per_example", decision: .allow, sessionID: Self.session)
    }
    await #expect(throws: SourceError.notSupported) { try await api.send(key: .enter, sessionID: Self.session) }
  }

  @Test func sessionStatusUsesTheLatestTurnAndOwnedPendingRequests() async throws {
    let raw = try Fixture.data("real/opencode/session.json")
    let object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    let fixture = try #require((object["data"] as? [[String: Any]])?.first)
    func state(_ outcome: String?, busy: Int) throws -> SessionState {
      var row = fixture
      row["outcome"] = outcome
      row["time"] = ["created": 0, "updated": 2, "idle": 2, "busy": busy]
      let bytes = try JSONSerialization.data(withJSONObject: row)
      return try JSONDecoder().decode(OpenCodeRecords.Session.self, from: bytes).state
    }
    #expect(try state(nil, busy: 0) == .idle)
    #expect(try state("succeeded", busy: 1) == .done)
    #expect(try state("interrupted", busy: 1) == .idle)
    #expect(try state("failed", busy: 1) == .failed)
    #expect(try state("failed", busy: 3) == .working)
    let unrelated = Data(
      #"{"location":{"directory":"/example/project"},"data":[{"id":"per_other","sessionID":"ses_other"}]}"#
        .utf8
    )
    let ask = Data(
      #"{"location":{"directory":"/example/project"},"data":[{"id":"frm_example","sessionID":"ses_example"}]}"#
        .utf8
    )
    let wrongLocation = Data(#"{"location":{"directory":"/elsewhere"},"data":[]}"#.utf8)
    #expect(try await source(permission: wrongLocation).discover().first?.state == .unknown)
    #expect(try await source(permission: unrelated).discover().first?.state == .failed)
    #expect(try await source(form: ask).discover().first?.state == .needsYou(reason: .question))
    #expect(try await source(permission: Data("{}".utf8)).discover().first?.state == .unknown)
  }

  @Test func requiredFieldsCannotDisappearSilently() async throws {
    let badSession = OpenCodeSource { _ in Data(#"{"data":[{"id":"ses_example"}]}"#.utf8) }
    await #expect(throws: DecodingError.self) { _ = try await badSession.discover() }
    let badMessage = OpenCodeSource { _ in
      Data(#"{"data":[{"id":"msg_example","time":{"created":1},"type":"user"}]}"#.utf8)
    }
    await #expect(throws: URLError.self) { _ = try await badMessage.transcript(sessionID: Self.session, limit: 1) }
    await #expect(throws: SourceError.self) { _ = try await badMessage.transcript(sessionID: "../api/info", limit: 1) }
  }

  @Test func assistantTextAndToolEntriesKeepTheirOriginalOrder() async throws {
    let api = OpenCodeSource { _ in
      Data("""
      {"data":[{"id":"msg_a","time":{"created":1},"type":"assistant",
      "content":[{"type":"tool","name":"read"},{"type":"text","text":"Ready"}]},
      {"id":"msg_u","time":{"created":0},"type":"user","text":"Check"}]}
      """.utf8)
    }
    let entries = try await api.transcript(sessionID: Self.session, limit: 10)
    #expect(entries.map(\.role) == [.user, .tool, .assistant])
    #expect(entries.map(\.text) == ["Check", "read", "Ready"])
  }

  @Test func budgetedTranscriptFollowsServerCursorAndDeduplicatesPages() async throws {
    let calls = Mutex<[String]>([])
    let api = OpenCodeSource { path in
      calls.withLock { $0.append(path) }
      let ids: [String]
      let cursor: String?
      if path.hasSuffix("&order=desc") {
        ids = ["msg_c", "msg_b"]
        cursor = "older+&/="
      } else if path.hasSuffix("&cursor=older%2B%26%2F%3D") {
        ids = ["msg_b", "msg_a"]
        cursor = nil
      } else {
        throw URLError(.badURL)
      }
      let rows: [[String: Any]] = ids.map { ["id": $0, "type": "user", "time": ["created": 1], "text": $0] }
      return try JSONSerialization.data(withJSONObject: ["data": rows, "cursor": ["next": cursor]])
    }
    let entries = try await api.transcript(sessionID: Self.session, limit: 3)
    #expect(entries.map(\.id) == ["msg_a", "msg_b", "msg_c"])
    #expect(calls.withLock { $0.count } == 2)
  }

  @Test func serviceRegistrationMustBePrivateAndCannotBeASymlink() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let bytes = try JSONSerialization.data(withJSONObject: [
      "url": "http://127.0.0.1:4096", "version": "2.4.1", "pid": getpid(), "password": "fixture",
    ])
    let file = try temp.write("opencode/service.json", bytes)
    let root = temp.url.path
    #expect(chmod(file.path, 0o600) == 0)
    #expect(OpenCodeService.current(root: root) != nil)
    #expect(chmod(file.path, 0o644) == 0)
    #expect(OpenCodeService.current(root: root) == nil)
    let target = try temp.write("opencode/other", bytes)
    #expect(chmod(target.path, 0o600) == 0)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    #expect(OpenCodeService.current(root: root) == nil)
  }

  @Test func registrationOnlyAcceptsLoopbackHTTP() {
    func endpoint(_ value: String) -> OpenCodeService? {
      OpenCodeService(.init(url: value, password: "fixture", version: "2.4.1", pid: 123))
    }
    #expect(endpoint("http://127.0.0.1:4096") != nil)
    #expect(endpoint("http://localhost:4096")?.base.host == "127.0.0.1")
    for invalid in [
      "https://127.0.0.1:4096",
      "http://machine.example:4096",
      "http://100.64.0.1:4096",
      "http://127.0.0.1:4096/path",
      "http://127.0.0.1:4096?url=elsewhere",
    ] {
      #expect(endpoint(invalid) == nil)
    }
  }
}
