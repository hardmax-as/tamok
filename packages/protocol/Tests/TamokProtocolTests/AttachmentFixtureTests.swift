import Foundation
@testable import TamokProtocol
import Testing

/// Attachments and file previews (TAM-25): `uploadAttachment` and `readFile`, and the `attachmentStored` and
/// `fileContent` answers. In their own file and fixtures so other protocol additions do not touch them.
@Suite(.timeLimit(.minutes(5)))
struct AttachmentFixtureTests {
  static let session = "zmx:supa-0001"
  /// The first 16 bytes of a PNG file.
  static let pngHead = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52])

  static let requests: [ClientFrame] = [
    .uploadAttachment(
      requestId: "req-a1",
      sessionId: session,
      chunk: AttachmentChunk(
        uploadId: "up-1", name: "IMG_0042.png", totalBytes: 16, offset: 0, data: pngHead, isLast: true
      )
    ),
    .readFile(
      requestId: "req-a2",
      sessionId: session,
      request: FileReadRequest(path: "docs/screens/login.png", thumbnailPixels: 480)
    ),
    .readFile(
      requestId: "req-a3",
      sessionId: session,
      request: FileReadRequest(path: "/Users/example/dev/app/NOTES.md", offset: 131_072)
    ),
  ]

  static let stored = ServerFrame.attachmentStored(StoredAttachment(
    requestId: "req-a1",
    sessionId: session,
    uploadId: "up-1",
    name: "20261127-160000-IMG_0042.png",
    path: "/Users/example/Library/Application Support/Tamok/attachments/zmx_supa-0001/20261127-160000-IMG_0042.png",
    byteCount: 16,
    kind: .image,
    contentType: "image/png"
  ))

  static let content = ServerFrame.fileContent(FileContent(
    requestId: "req-a2",
    sessionId: session,
    path: "docs/screens/login.png",
    name: "login.png",
    kind: .image,
    contentType: "image/jpeg",
    totalBytes: 16,
    offset: 0,
    data: pngHead,
    isLast: true,
    isThumbnail: true
  ))

  @Test func requestsMatchGoldenFile() throws {
    try GoldenFixture.assert(Self.requests, file: "client-attachments.v1.json")
    // An older host cannot decode them but still finds the requestId and answers notSupported.
    for request in Self.requests {
      let data = try WireCoding.wireEncoder().encode(request)
      #expect(ClientFrame.requestId(inUndecodable: data)?.hasPrefix("req-a") == true)
    }
  }

  @Test func storedMatchesGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.stored, file: "server-attachment-stored.v1.json")
    #expect(Self.stored.seq == nil)
  }

  @Test func fileContentMatchesGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.content, file: "server-file-content.v1.json")
    #expect(Self.content.seq == nil)
  }

  /// A new kind from a newer host decodes as `.unknown` instead of failing the whole frame.
  @Test func unknownKindDecodesAsUnknown() throws {
    #expect(try WireCoding.decoder().decode(FileKind.self, from: Data(#""video""#.utf8)) == .unknown)
  }

  /// A full chunk, base64 encoded in its frame, still fits the WebSocket frame limit.
  @Test func fullChunkFitsInOneFrame() throws {
    let chunk = AttachmentChunk(
      uploadId: String(repeating: "u", count: 64),
      name: String(repeating: "n", count: WireLimits.maxAttachmentNameCharacters),
      totalBytes: WireLimits.maxAttachmentBytes,
      offset: WireLimits.maxAttachmentBytes - WireLimits.attachmentChunkBytes,
      data: Data(repeating: 0xFF, count: WireLimits.attachmentChunkBytes),
      isLast: true
    )
    let requestId = String(repeating: "r", count: 128)
    let upload = ClientFrame.uploadAttachment(requestId: requestId, sessionId: "s", chunk: chunk)
    #expect(try WireCoding.wireEncoder().encode(upload).count < WireLimits.maxFrameBytes)
    let reply = ServerFrame.fileContent(FileContent(
      requestId: requestId, sessionId: "s",
      path: String(repeating: "p", count: WireLimits.maxPathCharacters), name: "n", kind: .image,
      contentType: "image/png", totalBytes: 1, offset: 0,
      data: Data(repeating: 0xFF, count: WireLimits.attachmentChunkBytes), isLast: false
    ))
    #expect(try WireCoding.wireEncoder().encode(reply).count < WireLimits.maxFrameBytes)
  }

  /// The retention setting (TAM-25): only the listed choices apply; older hosts send no value.
  @Test func retentionSettingAcceptsOnlyTheChoices() {
    var settings = HostSettings(
      hostName: "Mac", pushEnabled: false, pushDone: false, pushPreview: true, pushLimits: false,
      njunisEnabled: false, asOf: GoldenFixtureTests.sampleDate
    )
    #expect(settings.attachmentRetentionDays == nil)
    let key = HostSettingKey.attachmentRetentionDays
    let thirty = settings.apply(SettingChange(key: key, value: .string("30")))
    #expect(thirty)
    #expect(settings.attachmentRetentionDays == 30)
    let three = settings.apply(SettingChange(key: key, value: .string("3")))
    let flag = settings.apply(SettingChange(key: key, value: .bool(true)))
    #expect(!three && !flag)
    #expect(settings.attachmentRetentionDays == 30)
    #expect(HostSettingKey.all.contains(key) && HostSettingKey.stringKeys.contains(key))
  }
}
