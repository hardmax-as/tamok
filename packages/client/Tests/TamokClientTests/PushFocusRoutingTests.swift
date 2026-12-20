import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@MainActor
extension MultiHostPushTests {
  @Test func relayAlertWithoutPreviewOpensOnlyThePairingThatPassedFocus() async throws {
    let session = "fixture:auth", reference = PushReference.forSession(session)
    let focus = PushReference.focus(pairingKeyID: Self.keyB, sessionReference: reference)
    let url = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "protocol/Fixtures/relay-focus.v1.json")
    let payload = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let target = try #require(PushPayloadReader.target(in: payload))
    let delivered: [AnyHashable: Any] = ["tamok": ["session": reference]]
    #expect(PushPayloadReader.target(in: delivered, displayedFocus: focus) == target)
    #expect(PushPayloadReader.target(in: payload, displayedFocus: reference) == nil)
    let first = HostSessionKey(hostId: "mbp", sessionId: session)
    let second = HostSessionKey(hostId: "mini", sessionId: session)
    var cold = Self.hosts
    cold[1].sessionIds = []
    #expect(PushRouting.sessionKey(for: target, in: cold) == nil)
    #expect(PushRouting.presentation(target: target, viewing: first, hosts: cold) == .banner)
    var polls = 0
    let opened = await PushRouting.waitForSession(target: target, hosts: {
      polls += 1
      return polls == 1 ? cold : Self.hosts
    }, poll: .zero)
    #expect(opened == second)
    #expect(PushRouting.presentation(target: target, viewing: first, hosts: Self.hosts) == .banner)
    #expect(PushRouting.presentation(target: target, viewing: second, hosts: Self.hosts) == .none)
    var conflicting = target
    conflicting.keyId = Self.keyA
    #expect(PushRouting.sessionKey(for: conflicting, in: Self.hosts) == nil)
    #expect(PushRouting.sessionKey(for: target, in: [Self.hosts[0]]) == nil)
    let malformed: [AnyHashable: Any] = ["aps": ["filter-criteria": 42], "tamok": ["session": reference]]
    #expect(PushPayloadReader.target(in: malformed) == nil)
  }
}
