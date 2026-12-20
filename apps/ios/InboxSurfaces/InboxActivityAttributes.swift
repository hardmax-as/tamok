import ActivityKit
import TamokProtocol

nonisolated struct InboxActivityAttributes: ActivityAttributes {
  typealias ContentState = LiveActivityCounts
  let hostID: String
  /// Older activities encoded an unchecked name in `machine`. Ignore it when restoring those activities.
  let displayName: String?
}
