import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ConversationPreviewTests {
  @Test func pdfReadsUseTheNormalChunkAndFilePolicy() throws {
    let tree = try FileAccessPolicyTests.Tree(base: makeTempDirectory())
    defer { try? FileManager.default.removeItem(at: tree.base) }
    let path = tree.worktree + "/report.pdf"
    try tree.write(path, "%PDF-1.7\n" + String(repeating: "x", count: WireLimits.attachmentChunkBytes))
    let resolved = try tree.resolve("report.pdf")
    let first = try FilePreviewReader.read(realPath: resolved, offset: 0, thumbnailPixels: nil)
    #expect(first.kind == .pdf && !first.isLast)
    let last = try FilePreviewReader.read(realPath: resolved, offset: first.data.count, thumbnailPixels: nil)
    #expect(last.isLast && last.data.count == 9)
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    try handle.truncate(atOffset: UInt64(WireLimits.maxAttachmentBytes + 1))
    try handle.close()
    #expect(throws: WireError.self) { try FilePreviewReader.read(realPath: resolved, offset: 0, thumbnailPixels: nil) }
  }
}

extension ConversationPreviewTests {
  @Test func imageResultIsScopedToItsSessionAndDecodesAsAThumbnail() throws {
    let cache = TranscriptImages()
    let data = try Fixture.data("real/claude/tool-image.jsonl")
    let entries = TranscriptImages.$store
      .withValue(cache.writer(for: "one")) { ClaudeParsers.transcript(data, limit: 5) }
    #expect(entries.count == 1)
    let entry = try #require(entries.first)
    #expect(entry.toolName == "Read" && entry.text == "example.png")
    let result = try #require(entry.toolResult)
    #expect(result.failed == false && result.endedAt != nil && result.output == nil)
    let id = try #require(result.imageIDs.first)
    #if canImport(ImageIO)
      let request = FileReadRequest(path: id, thumbnailPixels: 100)
      #expect(try cache.read(request, sessionID: "one").contentType == "image/jpeg")
    #else
      let request = FileReadRequest(path: id, thumbnailPixels: nil)
      #expect(try cache.read(request, sessionID: "one").contentType == "image/png")
    #endif
    #expect(throws: WireError.self) { try cache.read(request, sessionID: "two") }
    let encoded = try JSONEncoder().encode(entries)
    let json = try #require(String(data: encoded, encoding: .utf8))
    #expect(!json.contains("iVBOR"))
    #expect(TranscriptImages.$store
      .withValue(cache.writer(for: "one")) { ClaudeParsers.transcript(data, limit: 5) } == entries)
  }

  @Test func imageSurvivesWhenTheTailBeginsAfterItsCall() throws {
    let cache = TranscriptImages()
    let data = try Fixture.data("real/claude/tool-image.jsonl")
    let line = try #require(data.split(separator: 10).last)
    let entries = TranscriptImages.$store.withValue(cache.writer(for: "one")) {
      ClaudeParsers.transcript(Data(line), limit: 1)
    }
    #expect(entries.first?.role == .tool)
    #expect(entries.first?.toolResult?.imageIDs.count == 1)
  }

  @Test func invalidOrOversizedImageIsSkipped() {
    let cache = TranscriptImages()
    TranscriptImages.$store.withValue(cache.writer(for: "one")) {
      for encoded in ["invalid", Data("hello".utf8).base64EncodedString(), String(repeating: "A", count: 1_500_000)] {
        #expect(TranscriptImages.capture(["type": "base64", "media_type": "image/png", "data": encoded]) == nil)
      }
    }
  }

  @Test func claudeFailuresKeepOnlyACappedTextExcerpt() throws {
    var rows = try Fixture.lines("real/claude/tool-image.jsonl")
    let output = String(repeating: "large output\n", count: 400)
    rows[1]["message"] = ["role": "user", "content": [
      ["type": "tool_result", "tool_use_id": "call-a", "is_error": true, "content": output],
    ]]
    let data = Data(rows.map(JSONTest.line).joined(separator: "\n").utf8)
    let entry = try #require(ClaudeParsers.transcript(data, limit: 5).first)
    #expect(entry.toolResult?.failed == true)
    #expect(entry.toolResult?.output?.count == 2048)
    #expect(entry.toolResult?.output?.last == "…")
  }

  @Test func codexResultJoinsByCallID() throws {
    let entries = try CodexParsers.transcript(Fixture.data("real/codex/tool-result.jsonl"), limit: 5)
    #expect(entries.count == 1)
    let entry = try #require(entries.first)
    #expect(entry.toolName == "exec_command" && entry.text == "example")
    #expect(entry.toolResult?.failed == true && entry.toolResult?.endedAt != nil)
    #expect(entry.toolResult?.output?.hasSuffix("Example failure") == true)
  }
}
