import Foundation
@testable import TamokHost
import TamokProtocol

enum OpenCodeConformance {
  static func world(running: Bool) -> ConformanceWorld {
    let source = running ? OpenCodeSource(read: { route in
      switch route {
      case "/api/session?limit=50&order=desc&archived=false": try Fixture.data("real/opencode/session.json")
      case "/api/permission/request?location%5Bdirectory%5D=%2Fexample%2Fproject":
        try Fixture.data("real/opencode/permission.json")
      case "/api/form?location%5Bdirectory%5D=%2Fexample%2Fproject":
        Data(#"{"location":{"directory":"/example/project"},"data":[]}"#.utf8)
      case "/api/session/ses_example/message?limit=16&order=desc": try Fixture.data("real/opencode/messages.json")
      case "/api/session/ses_example/message?limit=16&cursor=fixture%2Dcursor": Data(#"{"data":[]}"#.utf8)
      default: throw URLError(.badURL)
      }
    }) : OpenCodeSource(service: { nil })
    let row = ExpectedSession(
      id: "ses_example",
      agent: "opencode",
      state: .needsYou(reason: .permission),
      statusSource: .programStatus,
      target: "service",
      capabilities: [.readTranscript]
    )
    return ConformanceWorld(
      source: source,
      expected: running ? [row] : [],
      received: { [] },
      calls: { [] },
      probesWhenNotRunning: [],
      cleanup: {}
    )
  }
}
