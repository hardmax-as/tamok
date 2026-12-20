import Foundation
@testable import TamokProtocol
import Testing

/// Client frames for the session view (TAM-17 interrupt and send, TAM-33 keys sheet), in their own golden
/// file so parallel protocol additions do not touch it.
@Suite(.timeLimit(.minutes(5)))
struct SessionViewFrameTests {
  static let fixtures = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Fixtures")

  static let frames: [ClientFrame] = [
    .interruptAndSend(requestId: "req-6", sessionId: "zmx:supa-0001", text: "Stop, use pnpm instead"),
    .paste(requestId: "req-7", sessionId: "zmx:supa-0001", text: "/Users/example/dev/app/README.md"),
    .sendKey(requestId: "req-8", sessionId: "zmx:supa-0001", key: .backspace),
    .sendKey(requestId: "req-9", sessionId: "zmx:supa-0001", key: .nine),
    .sendKey(requestId: "req-10", sessionId: "zmx:supa-0001", key: .ctrlR),
  ]

  @Test func sessionViewFramesMatchGoldenFile() throws {
    let url = Self.fixtures.appending(path: "client-session-view.v1.json")
    let encoded = try WireCoding.encoder().encode(Self.frames)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode([ClientFrame].self, from: golden) == Self.frames)
    #expect(encoded == golden, "Encoded frames differ from the golden file; re-record only on purpose")
  }

  /// The keys that existed before the keys sheet keep their wire names, so older hosts still accept them.
  @Test func existingKeysKeepTheirWireNames() {
    let names: [TerminalKey: String] = [
      .enter: "enter", .escape: "escape", .tab: "tab", .shiftTab: "shiftTab", .up: "up", .down: "down",
      .left: "left", .right: "right", .ctrlC: "ctrlC", .one: "1", .two: "2", .three: "3", .yes: "y", .no: "n",
    ]
    for (key, name) in names {
      #expect(key.rawValue == name)
    }
  }

  @Test func digitsOneToNineAreKeys() {
    #expect(TerminalKey.digits.map(\.rawValue) == ["1", "2", "3", "4", "5", "6", "7", "8", "9"])
  }

  /// Sticky Ctrl: every letter has exactly one control key, and nothing else does.
  @Test func everyLetterHasOneControlKey() {
    let letters = "abcdefghijklmnopqrstuvwxyz"
    let keys = letters.compactMap { TerminalKey.control($0) }
    #expect(keys.count == 26)
    #expect(Set(keys).count == 26)
    #expect(TerminalKey.control("c") == .ctrlC)
    #expect(TerminalKey.control("R") == .ctrlR)
    #expect(TerminalKey.control("1") == nil)
    #expect(TerminalKey.control("å") == nil)
    #expect(TerminalKey.ctrlR.controlLetter == "r")
    #expect(TerminalKey.escape.controlLetter == nil)
    #expect(TerminalKey.controlKeys.count == 26)
  }

  /// A frame an older host does not know is a decoding error, never misread as another frame.
  @Test func unknownClientFramesFailToDecode() {
    let future = Data(#"{"somethingNew":{"requestId":"r1"}}"#.utf8)
    #expect(throws: DecodingError.self) { try WireCoding.decoder().decode(ClientFrame.self, from: future) }
    #expect(ClientFrame.requestId(inUndecodable: future) == "r1")
    #expect(ClientFrame.requestId(inUndecodable: Data("not json".utf8)) == nil)
    #expect(ClientFrame.requestId(inUndecodable: Data(#"{"ping":{"nonce":1}}"#.utf8)) == nil)
  }
}
