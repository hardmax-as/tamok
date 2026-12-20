import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ClaudePhotoMessageTests {
  /// A synthetic 16 x 16 PNG, also used by the tool-image fixture.
  private var image: [String: Any] {
    ["type": "image", "source": [
      "type": "base64", "media_type": "image/png", "data":
        "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGPomLmKJMQwqmFUw/DVAADiMssQBwCLowAAAABJRU5ErkJggg==",
    ]]
  }

  private func record(_ caption: String, ids: [Int], queued: Bool) -> String {
    let blocks: [[String: Any]] = [["type": "text", "text": caption], image, image]
    if queued {
      return JSONTest.line(["type": "attachment", "uuid": "queued", "attachment": [
        "type": "queued_command", "origin": ["kind": "human"], "prompt": blocks, "imagePasteIds": ids,
      ]])
    }
    return JSONTest.line(["type": "user", "uuid": "user", "imagePasteIds": ids, "message": ["content": blocks]])
  }

  @Test func twoCaptionsDrainedTogetherKeepTheirOwnEchoAndPhoto() throws {
    let caption = "[Image #84]First caption[Image #85]Second caption"
    let queued = record(caption, ids: [84, 85], queued: true)
    let user = record(caption, ids: [84, 85], queued: false)
    let cache = TranscriptImages()
    func parse(_ rows: String) -> [TranscriptEntry] {
      TranscriptImages.$store.withValue(cache.writer(for: "one")) {
        ClaudeParsers.transcript(Data(rows.utf8), limit: 200)
      }
    }
    // Claude has read a `queued_command` (TAM-184): only what still waits in its queue stays `.queued`.
    #expect(parse(queued).map(\.kind) == [nil, nil])
    let entries = parse(queued + "\n" + user)
    #expect(entries.map(\.text) == ["[Image #84]First caption", "[Image #85]Second caption"])
    #expect(Set(entries.map(\.id)).count == 2)
    for entry in entries {
      let id = try #require(entry.userImageIDs?.first)
      #if canImport(ImageIO)
        let request = FileReadRequest(path: id, thumbnailPixels: 480)
        #expect(try cache.read(request, sessionID: "one").contentType == "image/jpeg")
      #else
        let request = FileReadRequest(path: id, thumbnailPixels: nil)
        #expect(try cache.read(request, sessionID: "one").contentType == "image/png")
      #endif
      #expect(throws: WireError.self) { try cache.read(request, sessionID: "other") }
    }
    let encoded = try WireCoding.wireEncoder().encode(entries)
    let json = try #require(String(data: encoded, encoding: .utf8))
    #expect(!json.contains("iVBOR"))
  }

  @Test(arguments: [
    "[Image #84][Image #85]One caption", "[Image #99]First[Image #85]Second",
    "[Image #84]First[Image #184467440737095516160]Other[Image #85]Second",
  ])
  func adjacentPhotosOrUnverifiedMarkersKeepOneMessage(caption: String) {
    let line = record(caption, ids: [84, 85], queued: false)
    #expect(ClaudeParsers.transcript(Data(line.utf8), limit: 200).map(\.text) == [caption])
  }
}
