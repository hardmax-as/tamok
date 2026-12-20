import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CIAlertTests {
  @Test func ciSettingIsAllowListed() throws {
    let changes = [SettingChange(key: "pushCI", value: .bool(false))]
    #expect(try HostSettingsFile.validate(changes) == changes)
  }
}

extension CIAlertTests {
  static func session(_ file: String, id: String = "fixture:ci") throws -> SessionSummary {
    let badge = try #require(PullRequestParser.badge(Fixture.data("synthetic/gh/ci-\(file).json")))
    return SessionSummary(
      id: id,
      title: "Private title",
      agent: "codex",
      source: "fixture",
      cwd: "/tmp/private-repo",
      state: .idle,
      statusSource: .stateFile,
      updatedAt: Date(),
      repoRoot: "/tmp/private-repo"
    )
    .withInboxRow(InboxRow(pullRequest: badge))
  }

  @Test func recordedCheckShapesAndDurations() throws {
    for (file, expected) in [
      ("passing", PullRequestBadge.Checks.passing),
      ("failing", .failing),
      ("pending", .pending),
      ("mixed", .failing),
      ("draft", .failing),
    ] {
      let badge = try #require(Self.session(file).inboxRow?.pullRequest)
      #expect(badge.checks == expected)
      #expect(badge.title == "Refactor auth middleware")
      #expect(badge.checkRuns?.first?.name == "swift")
      #expect(badge.checkRuns?.first?.durationSeconds == (file == "pending" ? nil : 120))
      #expect(badge.checkRuns?.first?.url == "https://github.com/example/shop/actions/runs/1/job/1")
      #expect(badge.failingCount == (expected == .failing ? 1 : 0))
    }
  }

  @Test func firstReadingTransitionsCooldownAndSharedPR() throws {
    var alerts = CIAlerts()
    let time = Date(timeIntervalSince1970: 1000)
    #expect(try alerts.observe(Self.session("pending"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(Self.session("failing"), at: time, enabled: true) != nil)
    #expect(try alerts.observe(Self.session("failing", id: "other"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(Self.session("passing"), at: time.addingTimeInterval(599), enabled: true) == nil)
    #expect(try alerts.observe(Self.session("failing"), at: time.addingTimeInterval(600), enabled: true) != nil)
    #expect(try alerts.observe(Self.session("passing"), at: time.addingTimeInterval(1200), enabled: true) != nil)
  }

  @Test func draftDisabledMissingAndFirstFailureStayQuiet() throws {
    var alerts = CIAlerts()
    let time = Date()
    #expect(try alerts.observe(Self.session("failing"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(Self.session("passing"), at: time, enabled: false) == nil)
    #expect(try alerts.observe(Self.session("draft"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(Self.session("failing"), at: time, enabled: true) == nil)
    var missing = try Self.session("passing")
    missing.inboxRow = nil
    #expect(alerts.observe(missing, at: time, enabled: true) == nil)
    #expect(try alerts.observe(Self.session("passing"), at: time, enabled: true) != nil)
  }

  @Test func privateDetailsAreOnlyInEncryptedPreview() throws {
    var alerts = CIAlerts()
    let time = Date()
    _ = try alerts.observe(Self.session("pending"), at: time, enabled: true)
    let alert = try #require(try alerts.observe(Self.session("failing"), at: time, enabled: true))
    let key = PushPreviewKey.generate()
    let data = try #require(alert.message(hostName: "host", preview: true).payload(for: key))
    let body = try JSONDecoder().decode(PushBody.self, from: data)
    #expect(body.aps.alert?.title == "CI failed · #30")
    let preview = try #require(body.tamok.preview)
    #expect(PushPreviewCrypto.open(preview, with: key)?.body == "private-repo · swift · 120 s")
    var outer = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var metadata = try #require(outer["tamok"] as? [String: Any])
    metadata.removeValue(forKey: "preview")
    outer["tamok"] = metadata
    let text = try #require(String(bytes: JSONSerialization.data(withJSONObject: outer), encoding: .utf8))
    #expect(!text.contains("private-repo") && !text.contains("swift") && !text.contains("120 s"))
    #expect(alert.message(hostName: "host", preview: false).preview == nil)
  }

  @Test func defaultsOnAndSavedFalseSurvivesReload() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": temp.url.path]).pushCI)
    try HostSettingsFile.write([SettingChange(key: "pushCI", value: .bool(false))], directory: temp.url)
    #expect(try !HostConfig.load(environment: ["TAMOK_DATA_DIR": temp.url.path]).pushCI)
  }
}

extension CIAlertTests {
  @Test func notifierUsesCISettingAndSharedCooldown() async throws {
    let clock = TestClock()
    let (notifier, transport) = try await PushNotifierTests().makeNotifier(clock: clock)
    await notifier.handle(.snapshot(seq: 0, sessions: []))
    // The provider's first result arrives after the registry snapshot: still a silent baseline.
    try await notifier.handle(.sessionUpdated(seq: 1, session: Self.session("pending")))
    #expect(transport.requests.isEmpty)
    try await notifier.handle(.sessionUpdated(seq: 2, session: Self.session("mixed")))
    #expect(PushNotifierTests().titles(transport) == ["CI failed · #30"])
    try await notifier.handle(.sessionUpdated(seq: 3, session: Self.session("failing", id: "other")))
    #expect(transport.requests.count == 1)
    try await notifier.handle(.snapshot(seq: 3, sessions: [Self.session("failing")]))
    try await notifier.handle(.sessionUpdated(seq: 3, session: Self.session("passing")))
    #expect(transport.requests.count == 1, "a snapshot must preserve the cooldown")
    try await notifier.handle(.sessionUpdated(seq: 3, session: Self.session("failing")))
    try await notifier.handle(.sessionUpdated(seq: 3, session: Self.session("pending")))
    clock.advance(600)
    try await notifier.handle(.sessionUpdated(seq: 4, session: Self.session("passing")))
    #expect(PushNotifierTests().titles(transport) == ["CI failed · #30", "CI recovered · #30"])
    await notifier.configure(hostName: "host", pushDone: false, pushPreview: true, enabled: true, pushCI: false)
    clock.advance(600)
    try await notifier.handle(.sessionUpdated(seq: 5, session: Self.session("failing")))
    #expect(transport.requests.count == 2)
    await notifier.configure(hostName: "host", pushDone: false, pushPreview: true, enabled: true, pushCI: true)
    try await notifier.handle(.sessionUpdated(seq: 6, session: Self.session("failing")))
    #expect(transport.requests.count == 2, "enabling does not replay the muted transition")
    await notifier.configure(hostName: "host", pushDone: false, pushPreview: true, enabled: false)
    try await notifier.handle(.sessionUpdated(seq: 7, session: Self.session("passing")))
    #expect(transport.requests.count == 2)
  }
}

extension CIAlertTests {
  @Test func fixtureCIChecksFollowTheAggregateWithoutAgentInput() async throws {
    let sources = await FixtureSource.demoSources(replyDelay: nil)
    let source = try #require(sources.first { $0.id == "fixture" })
    for status: PullRequestBadge.Checks in [.pending, .failing, .passing, .unknown] {
      try await source.setCI(status, sessionID: "auth")
      let session = try #require(try await source.discover().first { $0.id == "auth" })
      let badge = try #require(session.inboxRow?.pullRequest)
      #expect(badge.checks == status)
      #expect(badge.checkRuns?.first?.state.rawValue == status.rawValue)
      #expect(badge.checkRuns?.first?.durationSeconds == (status == .pending || status == .unknown ? nil : 120))
    }
    #expect(await source.recordedWrites.isEmpty)
  }

  @Test func statusContextsAndInvalidDatesHaveNoInventedDuration() throws {
    let data = JSONTest.data([
      "number": 1, "state": "OPEN", "statusCheckRollup": [
        ["context": "External check", "state": "FAILURE", "targetUrl": "https://checks.example.com/1"],
        [
          "name": "Invalid dates",
          "status": "COMPLETED",
          "conclusion": "SUCCESS",
          "startedAt": "2026-11-28T12:00:00Z",
          "completedAt": "2026-11-28T11:00:00Z",
          "detailsUrl": "javascript:alert(1)",
        ],
      ],
    ])
    let badge = try #require(PullRequestParser.badge(data))
    #expect(badge.failingCount == 1)
    #expect(badge.checkRuns?.first?.url == "https://checks.example.com/1")
    #expect(badge.checkRuns?.allSatisfy { $0.durationSeconds == nil } == true)
    #expect(badge.checkRuns?.last?.url == nil)
  }
}
