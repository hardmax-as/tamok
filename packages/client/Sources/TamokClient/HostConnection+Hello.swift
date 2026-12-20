import Foundation
import TamokProtocol

extension HostConnection {
  /// The hello's optional requests. Each is left out unless asked for, so older hosts see the hello they know.
  static func askFor(_ hello: inout Hello, agentMarks: Bool, sizeControl: Bool, configuration: Configuration) {
    hello.agentSearchVersion = 1
    hello.wantsAgentMarks = agentMarks ? true : nil
    hello.wantsSizeControl = sizeControl ? true : nil
    hello.wantsResources = configuration.wantsResources ? true : nil
    hello.groupsVersion = configuration.wantsGroups ? InboxGroups.wireVersion : nil
  }
}

extension HostConnection {
  func apply(_ frame: ServerFrame, at time: Date, generation current: Int) async {
    await store.apply(frame, at: time)
    if case .snapshot = frame, current == generation {
      forceSnapshot = false
    }
  }
}
