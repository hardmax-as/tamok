import Foundation

/// The complete dynamic content of one Mac's Live Activity. APNs receives only these counters.
public struct LiveActivityCounts: Codable, Hashable, Sendable {
  public var working = 0
  public var needsYou = 0

  public init() {}

  public init(states: some Sequence<SessionState>) {
    for state in states {
      switch state {
      case .working: working += 1
      case .needsYou: needsYou += 1
      default: break
      }
    }
  }
}
