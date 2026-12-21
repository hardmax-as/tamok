import Foundation
@testable import TamokProtocol
import Testing

/// Keys, Stop and Paste with the shell instance the user saw (TAM-144). A keeper session needs it; an older app sends
/// none, and its frames decode with nil.
@Suite(.timeLimit(.minutes(5)))
struct KeeperKeyboardFixtureTests {
  static let instance = UUID(uuid: (
    0x5E, 0x0F, 0x0C, 0x8A, 0x7A, 0x57, 0x4A, 0x9B, 0x9C, 0x1E, 0x3C, 0x1A, 0x0E, 0x6B, 0x2F, 0x10
  ))

  @Test func framesWithTheShellInstanceMatchGoldenFile() throws {
    let frames: [ClientFrame] = [
      .sendKey(requestId: "r-1", sessionId: "keeper:build", key: .escape, terminalInstance: Self.instance),
      .interruptAndSend(requestId: "r-2", sessionId: "keeper:build", text: "stop", terminalInstance: Self.instance),
      .paste(requestId: "r-3", sessionId: "keeper:build", text: "make test", terminalInstance: Self.instance),
    ]
    try GoldenFixture.assert(frames, file: "client-keeper-keyboard.v1.json")
  }

  @Test func framesFromAnOlderAppDecodeWithoutAnInstance() throws {
    let golden = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: "client-writes.v1.json"))
    let frames = try WireCoding.decoder().decode([ClientFrame].self, from: golden)
    var checked = 0
    for frame in frames {
      switch frame {
      case let .sendKey(_, _, _, instance), let .interruptAndSend(_, _, _, instance, _), let .paste(_, _, _, instance):
        #expect(instance == nil)
        checked += 1
      default: continue
      }
    }
    #expect(checked > 0)
  }
}
