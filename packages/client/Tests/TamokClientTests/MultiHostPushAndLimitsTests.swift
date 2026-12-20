import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Push routing and usage limits across machines (TAM-55).
@Suite(.timeLimit(.minutes(5)))
struct MultiHostPushTests {
  static let keyA = String(repeating: "a", count: 16)
  static let keyB = String(repeating: "b", count: 16)

  static let hosts = [
    PushRoutingHost(id: "mbp", names: ["MacBook Pro"], pushKeyId: keyA, sessionIds: ["zmx:shop", "fixture:auth"]),
    PushRoutingHost(id: "mini", names: ["Mac mini"], pushKeyId: keyB, sessionIds: ["fixture:auth", "zmx:backup"]),
  ]

  @Test func readsTheSendersNameAndKeyIdBesideTheReference() {
    let reference = PushReference.forSession("zmx:backup")
    let payload: [AnyHashable: Any] = [
      "aps": ["alert": ["title": "Codex needs you"]],
      "tamok": ["host": "Mac mini", "session": reference, "preview": ["v": 1, "kid": Self.keyB, "box": "x"]],
    ]
    #expect(PushPayloadReader.target(in: payload) == PushTarget(
      reference: reference,
      hostName: "Mac mini",
      keyId: Self.keyB
    ))
    #expect(PushPayloadReader.target(in: ["tamok": ["session": reference, "preview": ["kid": "short"]]])
      == PushTarget(reference: reference))
    #expect(PushPayloadReader.target(in: ["tamok": ["host": "Mac mini"]]) == nil, "a test push has no session")
  }

  @Test func aReferenceResolvesAgainstEveryMachine() {
    let backup = PushTarget(reference: PushReference.forSession("zmx:backup"))
    #expect(PushRouting.sessionKey(for: backup, in: Self.hosts) == HostSessionKey(
      hostId: "mini",
      sessionId: "zmx:backup"
    ))
    let shop = PushTarget(reference: PushReference.forSession("zmx:shop"))
    #expect(PushRouting.sessionKey(for: shop, in: Self.hosts)?.hostId == "mbp")
    #expect(PushRouting.sessionKey(for: PushTarget(reference: PushReference.forSession("gone")), in: Self.hosts) == nil)
  }

  @Test func theSealingKeyThenTheHostNameBreakATie() {
    let reference = PushReference.forSession("fixture:auth")
    #expect(PushRouting.sessionKey(for: PushTarget(reference: reference, keyId: Self.keyB), in: Self.hosts)?
      .hostId == "mini")
    #expect(PushRouting.sessionKey(for: PushTarget(reference: reference, hostName: "Mac mini"), in: Self.hosts)?
      .hostId == "mini")
    #expect(PushRouting.sessionKey(
      for: PushTarget(reference: reference, hostName: "Mac mini", keyId: Self.keyA), in: Self.hosts
    )?.hostId == "mbp", "the key the host sealed with outranks a name")
    #expect(
      PushRouting.sessionKey(for: PushTarget(reference: reference), in: Self.hosts)?.hostId == "mbp",
      "otherwise the first machine"
    )
  }

  @Test func onlyThePushForTheSessionOnScreenOnItsMachineIsSilent() {
    let reference = PushReference.forSession("fixture:auth")
    let onMini = HostSessionKey(hostId: "mini", sessionId: "fixture:auth")
    let fromMini = PushTarget(reference: reference, keyId: Self.keyB)
    let fromLaptop = PushTarget(reference: reference, keyId: Self.keyA)
    #expect(PushRouting.presentation(target: fromMini, viewing: onMini, hosts: Self.hosts) == .none)
    #expect(PushRouting.presentation(target: fromLaptop, viewing: onMini, hosts: Self.hosts) == .banner)
    #expect(PushRouting.presentation(target: nil, viewing: onMini, hosts: Self.hosts) == .banner)
    #expect(PushRouting.presentation(target: fromMini, viewing: nil, hosts: Self.hosts) == .banner)
  }

  @Test func waitsForAnyMachineToKnowTheSession() async {
    var hosts: [PushRoutingHost] = []
    let target = PushTarget(reference: PushReference.forSession("zmx:late"))
    let waiting = Task { @MainActor in
      await PushRouting.waitForSession(target: target, hosts: { hosts }, poll: .milliseconds(10))
    }
    try? await Task.sleep(for: .milliseconds(40))
    hosts = [PushRoutingHost(id: "mini", names: [], pushKeyId: nil, sessionIds: ["zmx:late"])]
    #expect(await waiting.value == HostSessionKey(hostId: "mini", sessionId: "zmx:late"))
    let never = await PushRouting.waitForSession(
      target: PushTarget(reference: PushReference.forSession("never")), hosts: { hosts },
      timeout: .milliseconds(60), poll: .milliseconds(10)
    )
    #expect(never == nil)
  }

  @Test func theExtensionPicksTheKeyWhoseIdMatches() throws {
    let keys = InMemoryPushPreviewKeyStore()
    let laptop = PushPreviewKey.generate()
    let mini = PushPreviewKey.generate()
    try keys.save(laptop)
    try keys.save(mini)
    let content = PushPreviewContent(title: "Codex needs you", body: "Run the backup restore?")
    let envelope = try #require(PushPreviewCrypto.seal(content, with: mini))
    let payload: [AnyHashable: Any] = ["tamok": [
      "preview": ["v": envelope.version, "kid": envelope.keyId, "box": envelope.box],
    ]]
    #expect(PushPreviewDecoder.content(in: payload, key: keys.key(id:)) == content)
    #expect(Set(keys.keyIDs()) == [laptop.id, mini.id])
    try keys.delete(id: mini.id)
    #expect(PushPreviewDecoder.content(in: payload, key: keys.key(id:)) == nil, "a removed machine's key is gone")
    #expect(keys.key(id: laptop.id) == laptop, "the other machine's key stays")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct UsageLimitsMergeTests {
  static let now = Date(timeIntervalSince1970: 1_800_000_000)

  static func window(_ id: String, _ percent: Double?, resets: TimeInterval?, plan: String? = nil) -> UsageWindow {
    UsageWindow(
      id: id, agent: id.hasPrefix("codex") ? "codex" : "claude", windowMinutes: 10080, percentUsed: percent,
      resetsAt: resets.map { now.addingTimeInterval($0) }, plan: plan
    )
  }

  static func limits(_ windows: [UsageWindow], asOf: TimeInterval) -> UsageLimits {
    UsageLimits(windows: windows, asOf: now.addingTimeInterval(asOf))
  }

  @Test func oneAccountOnTwoMachinesShowsEachWindowOnceWithTheLatestReading() {
    let laptop = Self.limits([Self.window("claude:weekly_all", 37, resets: 86400)], asOf: -60)
    let mini = Self.limits([Self.window("claude:weekly_all", 41, resets: 86400 + 30)], asOf: -10)
    let merged = UsageLimitsMerge.merged([laptop, nil, mini], now: Self.now)
    #expect(merged?.windows.map(\.percentUsed) == [41])
    #expect(merged?.asOf == Self.now.addingTimeInterval(-10))
  }

  @Test func daemonAndRolloutWindowsForOneCodexPoolMergeAcrossMachines() {
    let rollout = Self.limits([Self.window("codex:codex:primary", 12, resets: 86400, plan: "pro")], asOf: -60)
    let daemon = Self.limits([Self.window("codex:codex:10080", 17, resets: 86400)], asOf: -10)
    #expect(UsageLimitsMerge.merged([rollout, daemon], now: Self.now)?.windows.map(\.percentUsed) == [17])
  }

  @Test func aKnownPercentageWinsOverAnUnknownOne() {
    let laptop = Self.limits([Self.window("claude:session", nil, resets: nil)], asOf: 0)
    let mini = Self.limits([Self.window("claude:session", 12, resets: 3600)], asOf: -300)
    #expect(UsageLimitsMerge.merged([laptop, mini], now: Self.now)?.windows.map(\.percentUsed) == [12])
  }

  @Test func historicalClaudeWindowNeedsAMatchingResetAcrossHosts() {
    var history = Self.window("claude:weekly_all", nil, resets: 86400)
    history.lastKnownPercent = 73
    history.capturedAt = Self.now - 2 * 86400
    let observed = Self.limits([history], asOf: 0)
    let unidentified = Self.limits([Self.window(history.id, nil, resets: nil)], asOf: -10)
    let fresh = Self.limits([Self.window(history.id, 75, resets: 86400)], asOf: -60)
    #expect(UsageLimitsMerge.merged([unidentified, observed], now: Self.now)?.windows.map(\.lastKnownPercent) == [
      nil,
      73,
    ])
    #expect(UsageLimitsMerge.merged([observed, fresh], now: Self.now)?.windows.map(\.percentUsed) == [75])
  }

  @Test func twoAccountsResettingAtDifferentTimesBothStay() {
    let laptop = Self.limits([Self.window("codex:codex:primary", 84, resets: 2 * 86400, plan: "pro")], asOf: 0)
    let mini = Self.limits([Self.window("codex:codex:primary", 10, resets: 5 * 86400, plan: "pro")], asOf: 0)
    let merged = UsageLimitsMerge.merged([laptop, mini], now: Self.now)
    #expect(merged?.windows.map(\.percentUsed) == [84, 10])
    #expect(merged?.windows.map(\.id) == ["codex:codex:primary", "codex:codex:primary#2"], "ids stay unique")
    let otherPlan = Self.limits([Self.window("codex:codex:primary", 5, resets: 2 * 86400, plan: "plus")], asOf: 0)
    #expect(UsageLimitsMerge.merged([laptop, otherPlan], now: Self.now)?.windows.count == 2)
  }

  @Test func aReadingFromBeforeTheResetIsDropped() {
    let stale = Self.limits([Self.window("claude:weekly_all", 99, resets: -60)], asOf: -7200)
    let fresh = Self.limits([Self.window("claude:weekly_all", 2, resets: 7 * 86400)], asOf: -7300)
    #expect(UsageLimitsMerge.merged([stale, fresh], now: Self.now)?.windows.map(\.percentUsed) == [2])
    #expect(UsageLimitsMerge.merged([nil, nil], now: Self.now) == nil)
  }
}
