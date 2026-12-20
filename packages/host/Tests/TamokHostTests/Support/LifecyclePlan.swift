import Foundation

/// Only the numbered plan is random. Each event finishes at an observable protocol boundary.
struct LifecyclePlan {
  enum Event: Equatable {
    case arrive(Int), answer(Int), expire, revoke
  }

  enum Disconnect: CaseIterable {
    case beforeHello, afterSnapshot, afterSubscribe, whileHolding
  }

  enum Cursor: CaseIterable {
    case fresh, checkpoint, current, tooOld, future
  }

  let disconnect: Disconnect
  let cursor: Cursor
  var events: [Event] = []

  init(seed: UInt64) {
    var rng = SplitMix64(seed: seed)
    func choose(_ count: Int) -> Int {
      Int(rng.next() % UInt64(count))
    }
    disconnect = Disconnect.allCases[choose(Disconnect.allCases.count)]
    cursor = Cursor.allCases[choose(Cursor.allCases.count)]
    var eligible: [Event] = [.arrive(0), .arrive(1), .expire, .expire, .revoke]
    while !eligible.isEmpty {
      let event = eligible.remove(at: choose(eligible.count))
      events.append(event)
      if case let .arrive(index) = event {
        eligible.append(.answer(index))
      }
    }
  }
}
