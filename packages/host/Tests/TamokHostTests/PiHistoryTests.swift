import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PiHistoryTests {
  private func fixture() throws -> String {
    try Fixture.text("synthetic/pi/hello.jsonl")
  }

  private func read(_ text: String, limit: Int = 200) throws -> [TranscriptEntry] {
    let bytes = Data(text.utf8)
    let header = try #require(PiHistory.Header.read(bytes))
    return try PiHistory.transcript(bytes, header: header, limit: limit, until: .now + .seconds(2))
  }

  @Test func persistedLeafAndCompactionSelectOnlyOneBranch() throws {
    let text = try fixture()
    #expect(try read(text).map(\.text) == ["Choose a color", "Tried blue", "Green"])
    let partial = #"{"type":"message","id":"draft","parentId":"old""#
    #expect(try read(text + partial, limit: 1).map(\.text) == ["Green"])
    let switched = text + partial + #","message":{"role":"user","content":"Start again"}}"# + "\n"
    #expect(try read(switched).map(\.text) == ["Choose a color", "Abandoned branch", "Start again"])
    let compacted = switched +
      #"{"type":"compaction","id":"c","parentId":"draft","firstKeptEntryId":"draft","summary":"Earlier colors"}"# + "\n"
    let entries = try read(compacted)
    #expect(entries.map(\.text) == ["Earlier colors", "Start again"])
    #expect(entries.first?.kind == .compactionSummary)
    let reset = compacted +
      #"{"type":"message","id":"fresh","parentId":null,"message":{"role":"user","content":"Fresh tree"}}"# + "\n"
    #expect(try read(reset).map(\.text) == ["Fresh tree"])
    let retainNone = compacted +
      #"{"type":"compaction","id":"d","parentId":"c","firstKeptEntryId":"d","summary":"All colors"}"# + "\n"
    #expect(try read(retainNone).map(\.text) == ["All colors"])
  }

  @Test func versionedInputAndMalformedTrees() throws {
    let text = try fixture()
    let legacy = try String(#require(text.split(separator: "\n").first))
      .replacingOccurrences(of: #""version":3,"#, with: "")
    let old = legacy + "\n" + #"{"type":"message","message":{"role":"user","content":"first"}}"# + "\n"
      + #"{"type":"message","message":{"role":"assistant","content":"second"}}"# + "\n"
      + #"{"type":"compaction","firstKeptEntryIndex":2,"summary":"summary"}"# + "\n"
    #expect(try read(old).map(\.text) == ["summary", "second"])
    #expect(try read(text.replacingOccurrences(of: #""version":3"#, with: #""version":2"#)).last?.text == "Green")
    #expect(PiHistory.Header
      .read(Data(text.replacingOccurrences(of: #""version":3"#, with: #""version":4"#).utf8)) == nil)
    for bad in [
      "bad",
      #"{"type":"label","id":"dup","parentId":"missing"}"#,
      #"{"type":"label","id":"root","parentId":null}"#,
      #"{"type":"label","id":"loop","parentId":"loop"}"#,
      String(repeating: "x", count: 512 * 1024 + 1),
    ] {
      #expect(throws: SourceError.notSupported) { try read(text + bad + "\n") }
    }
    let bytes = Data(text.utf8)
    let header = try #require(PiHistory.Header.read(bytes))
    #expect(throws: SourceError.notSupported) {
      try PiHistory.transcript(bytes, header: header, limit: 10, until: .now - .seconds(1))
    }
  }
}
