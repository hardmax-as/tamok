import AppIntents
import Foundation
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PinnedSessionFocusTests {
  @Test func focusTracksPinsAcrossHostsUnpinningAndRemoval() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = PushPreviewKey.generate().id, b = PushPreviewKey.generate().id
    let session = PushReference.forSession("same")
    let first = PushReference.focus(pairingKeyID: a, sessionReference: session)
    let second = PushReference.focus(pairingKeyID: b, sessionReference: session)
    func predicate(_ pins: Set<String>, _ pairings: [String: String]) throws -> NSPredicate {
      PinnedSessionFocusFilter.update(pins: pins, pairings: pairings, defaults: defaults)
      let stored = try #require(defaults.stringArray(forKey: PinnedSessionFocusFilter.storageKey))
      return try #require(PinnedSessionFocusFilter.context(pinnedOnly: true, criteria: stored)
        .notificationFilterPredicate)
    }
    let pinned = try predicate(["mac/same"], ["mac": a, "other": b])
    #expect(pinned.evaluate(with: first))
    #expect(!pinned.evaluate(with: second) && !pinned.evaluate(with: ""))
    let both = try predicate(["mac/same", "other/same"], ["mac": a, "other": b])
    #expect(both.evaluate(with: first) && both.evaluate(with: second))
    #expect(try !predicate([], ["mac": a]).evaluate(with: first))
    #expect(try !predicate(["mac/same"], [:]).evaluate(with: first))
    #expect(PinnedSessionFocusFilter.context(pinnedOnly: false, criteria: []).notificationFilterPredicate == nil)
  }
}
