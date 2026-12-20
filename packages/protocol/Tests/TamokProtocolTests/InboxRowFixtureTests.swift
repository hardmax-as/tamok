import Foundation
@testable import TamokProtocol
import Testing

/// Inbox row details (TAM-39, TAM-16, TAM-32) and the host status frame (TAM-21). In their own file and
/// fixtures so other protocol additions do not touch them.
@Suite(.timeLimit(.minutes(5)))
struct InboxRowFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let rows = ServerFrame.snapshot(
    seq: 12,
    sessions: [
      SessionSummary(
        id: "zmx:supa-0001",
        title: "Fix login redirect",
        agent: "claude",
        source: "zmx",
        cwd: "/Users/example/dev/app",
        state: .working,
        statusSource: .hook,
        updatedAt: sampleDate,
        branch: "fix/login"
      ).withInboxRow(InboxRow(
        lastActivityAt: sampleDate.addingTimeInterval(-90),
        activityLine: "$ pnpm test",
        pullRequest: PullRequestBadge(
          number: 3328,
          state: .open,
          checks: .pending,
          url: "https://github.com/example/app/pull/3328"
        )
      )),
      SessionSummary(
        id: "zmx:supa-0002",
        title: "Release notes",
        agent: "codex",
        source: "zmx",
        cwd: nil,
        state: .idle,
        statusSource: .stateFile,
        updatedAt: sampleDate
      ).withInboxRow(InboxRow(lastActivityAt: sampleDate.addingTimeInterval(-86400))),
    ]
  )

  static let hostStatus: [ServerFrame] = [
    .hostStatus(HostStatus(
      hostName: "Example's MacBook Pro",
      power: HostPower(onACPower: false, batteryPercent: 64, charging: false),
      asOf: sampleDate
    )),
    .hostStatus(HostStatus(
      hostName: "Example's Mac mini",
      power: HostPower(onACPower: true, batteryPercent: nil, charging: nil),
      asOf: sampleDate
    )),
    .hostStatus(HostStatus(hostName: "example-mac", power: nil, asOf: sampleDate)),
  ]

  @Test func inboxRowSnapshotMatchesGoldenFile() throws {
    try GoldenFixture.assert(Self.rows, file: "server-inbox-rows.v1.json")
  }

  @Test func hostStatusFramesMatchGoldenFile() throws {
    try GoldenFixture.assert(Self.hostStatus, file: "server-host-status.v1.json")
    #expect(Self.hostStatus.allSatisfy { $0.seq == nil })
  }

  /// A host that predates `inboxRow` sends sessions without it; they decode with nil.
  @Test func sessionsWithoutInboxRowStillDecode() throws {
    let golden = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: "server-snapshot.v1.json"))
    let frame = try WireCoding.decoder().decode(ServerFrame.self, from: golden)
    guard case let .snapshot(_, sessions) = frame else {
      Issue.record("expected a snapshot")
      return
    }
    #expect(sessions.count == 2)
    #expect(sessions.allSatisfy { $0.inboxRow == nil })
  }

  /// A newer host may send PR states and check results this app does not know. The session must still
  /// decode, with `.unknown`, never drop the whole snapshot.
  @Test func unknownPullRequestStatesDecodeAsUnknown() throws {
    let json = #"{"number":7,"state":"queued","checks":"neutral-ish"}"#
    let badge = try WireCoding.decoder().decode(PullRequestBadge.self, from: Data(json.utf8))
    #expect(badge.state == .unknown)
    #expect(badge.checks == .unknown)
    #expect(badge.url == nil)
  }

  @Test func anEmptyRowIsSentAsNil() {
    let session = SessionSummary(
      id: "x", title: "t", agent: "claude", source: "zmx", cwd: nil, state: .idle, statusSource: .hook,
      updatedAt: Self.sampleDate
    )
    #expect(session.withInboxRow(InboxRow()).inboxRow == nil)
    #expect(session.withInboxRow(InboxRow(activityLine: "$ ls")).inboxRow?.activityLine == "$ ls")
  }
}

/// The golden-file check shared by the fixture tests.
enum GoldenFixture {
  static func assert<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
