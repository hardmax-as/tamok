import Foundation
@testable import TamokProtocol
import Testing

/// Golden fixtures and backward-compatibility checks for Keep Awake (`TAM-243`) and notification tiers (`TAM-255`).
@Suite(.timeLimit(.minutes(5)))
struct KeepAwakeAndNotificationFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let preferences = NotificationPreferences(
    tier: .needsYouOnly,
    approvalPriority: .timeSensitive,
    donePriority: .passive,
    minimumDoneSeconds: 300,
    mutedSessionIds: ["zmx:supa-quiet"],
    mutedRepoPaths: ["/Users/example/dev/noisy-repo"]
  )

  static let settingsFrame = ServerFrame.settings(HostSettings(
    hostName: "Studio Mac",
    pushEnabled: true,
    pushDone: true,
    pushPreview: true,
    pushLimits: false,
    njunisEnabled: false,
    asOf: sampleDate,
    keepAwakeMode: .whileWorking,
    notificationPreferences: preferences
  ))

  static let statusFrame = ServerFrame.hostStatus(HostStatus(
    hostName: "Studio Mac",
    power: HostPower(onACPower: true, batteryPercent: 92, charging: false),
    asOf: sampleDate,
    keepAwakeActive: true
  ))

  @Test func settingsFrameWithKeepAwakeAndNotificationPreferencesMatchesGolden() throws {
    try assertGolden(Self.settingsFrame, file: "server-settings-keep-awake-notifications.v1.json")
    #expect(Self.settingsFrame.seq == nil)
  }

  @Test func hostStatusFrameWithKeepAwakeActiveMatchesGolden() throws {
    try assertGolden(Self.statusFrame, file: "server-host-status-keep-awake.v1.json")
    #expect(Self.statusFrame.seq == nil)
  }

  @Test func legacyFixturesWithoutNewFieldsDecodeCleanly() throws {
    let legacySettingsURL = GoldenFixtureTests.fixtures.appending(path: "server-settings.v1.json")
    let legacySettings = try WireCoding.decoder().decode(ServerFrame.self, from: Data(contentsOf: legacySettingsURL))
    guard case let .settings(settings) = legacySettings else {
      Issue.record("Expected settings frame")
      return
    }
    #expect(settings.keepAwakeMode == nil)
    #expect(settings.notificationPreferences == nil)

    let legacyStatusURL = GoldenFixtureTests.fixtures.appending(path: "server-host-status.v1.json")
    let legacyStatuses = try WireCoding.decoder().decode([ServerFrame].self, from: Data(contentsOf: legacyStatusURL))
    for frame in legacyStatuses {
      guard case let .hostStatus(status) = frame else { continue }
      #expect(status.keepAwakeActive == nil)
    }

    let emptyPrefs = try JSONDecoder().decode(NotificationPreferences.self, from: Data("{}".utf8))
    #expect(emptyPrefs == .default)
  }

  @Test func applyAcceptsValidKeepAwakeAndNotificationChangesAndRefusesInvalidValues() throws {
    guard case var .settings(settings) = Self.settingsFrame else { return }

    let setAlways = settings.apply(SettingChange(key: HostSettingKey.keepAwakeMode, value: .string("always")))
    #expect(setAlways && settings.keepAwakeMode == .always)
    let badMode = settings.apply(SettingChange(key: HostSettingKey.keepAwakeMode, value: .string("never")))
    let wrongType = settings.apply(SettingChange(key: HostSettingKey.keepAwakeMode, value: .bool(true)))
    #expect(!badMode && !wrongType && settings.keepAwakeMode == .always)

    let updated = NotificationPreferences(
      tier: .pinnedOnly,
      approvalPriority: .active,
      donePriority: .silent,
      minimumDoneSeconds: 60,
      mutedSessionIds: ["s1", "s1"],
      mutedRepoPaths: ["/Users/example/repo///"],
      pinnedSessionIds: ["zmx:pin-1", "zmx:pin-1"]
    )
    let encoded = try #require(updated.encodedSettingValue())
    let appliedPrefs = settings.apply(SettingChange(
      key: HostSettingKey.notificationPreferences, value: .string(encoded)
    ))
    #expect(appliedPrefs)
    #expect(settings.notificationPreferences?.tier == .pinnedOnly)
    #expect(settings.notificationPreferences?.mutedSessionIds == ["s1"])
    #expect(settings.notificationPreferences?.mutedRepoPaths == ["/Users/example/repo"])
    #expect(settings.notificationPreferences?.pinnedSessionIds == ["zmx:pin-1"])

    // Oversized mute/pin lists, control characters, negative duration, and malformed JSON are refused.
    let tooMany = NotificationPreferences(mutedSessionIds: (0 ... 200).map { "s-\($0)" })
    let rawTooMany = try #require(String(bytes: JSONEncoder().encode(tooMany), encoding: .utf8))
    #expect(NotificationPreferences.validateSettingValue(rawTooMany) == nil)
    let tooManyPins = NotificationPreferences(pinnedSessionIds: (0 ... 200).map { "p-\($0)" })
    let rawTooManyPins = try #require(String(bytes: JSONEncoder().encode(tooManyPins), encoding: .utf8))
    #expect(NotificationPreferences.validateSettingValue(rawTooManyPins) == nil)
    #expect(NotificationPreferences.validateSettingValue(#"{"pinnedSessionIds": ["bad\npin"]}"#) == nil)
    #expect(NotificationPreferences.validateSettingValue(#"{"minimumDoneSeconds": -1}"#) == nil)
    #expect(NotificationPreferences.validateSettingValue(#"{"mutedSessionIds": ["bad\nline"]}"#) == nil)
    #expect(NotificationPreferences.validateSettingValue("not-json") == nil)
  }

  @Test func scopedRulesAndOneShotDoneValidateSanitizeAndMatchSessionIdentifiers() throws {
    let scoped = NotificationPreferences(
      tier: .needsYouOnly,
      repoRules: ["/Users/example/dev/tamok///": .all],
      worktreeRules: ["/Users/example/worktrees/feat-a/": .muted],
      sessionRules: ["r-abcd1234": .all],
      notifyOnceDoneSessionIds: ["r-abcd1234", "r-abcd1234"]
    )
    let encoded = try #require(scoped.encodedSettingValue())
    let validated = try #require(NotificationPreferences.validateSettingValue(encoded))
    #expect(validated.repoRules == ["/Users/example/dev/tamok": .all])
    #expect(validated.worktreeRules == ["/Users/example/worktrees/feat-a": .muted])
    #expect(validated.sessionRules == ["r-abcd1234": .all])
    #expect(validated.notifyOnceDoneSessionIds == ["r-abcd1234"])

    // Suffix matching links raw rosta/mux names with host session IDs.
    #expect(NotificationPreferences.matchesSessionIdentifier("r-abcd1234", sessionId: "keeper_r-abcd1234"))
    #expect(NotificationPreferences.matchesSessionIdentifier("keeper_r-abcd1234", sessionId: "r-abcd1234"))
    #expect(NotificationPreferences.matchesSessionIdentifier("s123", sessionId: "zmx:s123"))
    #expect(!NotificationPreferences.matchesSessionIdentifier("abc", sessionId: "keeper_abc"))
    #expect(!NotificationPreferences.matchesSessionIdentifier("r-abcd1234", sessionId: "keeper_r-other999"))

    // Control characters and oversized rule maps are rejected.
    #expect(NotificationPreferences.validateSettingValue(#"{"repoRules": {"/bad\npath": "all"}}"#) == nil)
    #expect(NotificationPreferences.validateSettingValue(#"{"notifyOnceDoneSessionIds": ["bad\nid"]}"#) == nil)
    let tooManyRepos = NotificationPreferences(
      repoRules: Dictionary(uniqueKeysWithValues: (0 ... 200).map { ("/repo-\($0)", NotificationScopeMode.all) })
    )
    let rawTooManyRepos = try #require(String(bytes: JSONEncoder().encode(tooManyRepos), encoding: .utf8))
    #expect(NotificationPreferences.validateSettingValue(rawTooManyRepos) == nil)
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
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
